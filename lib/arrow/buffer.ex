# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.Buffer do
  @moduledoc """
  Encoders and decoders between in-memory values and Arrow's raw buffer
  layout.

  The Arrow columnar format spec describes the per-type set of buffers (a
  validity bitmap, value buffer, optional offset buffer, etc.). This module
  packs and unpacks each of those buffers in isolation. The higher-level
  `Arrow.Array` maps hold the packed buffers directly; `Arrow.Array.from_list/2`
  and `Arrow.Array.to_list/2` are the convenient way to go between whole
  columns and Elixir values, and are built on the functions here.

  ## Conventions

  - All multi-byte integers and floats are little-endian.
  - Bitmaps (validity, Bool values) are LSB-first: slot `i` is bit `i mod 8`
    of byte `floor(i / 8)`, with the least-significant bit being slot 0.
  - For validity bitmaps, `1` means valid, `0` means null.
  - When a buffer is materialised for the IPC body, callers are expected to
    pad it to an 8-byte boundary using `pad_to_alignment/2`.

  ## Non-finite floats

  BEAM floats cannot hold IEEE-754 NaN or infinities. In `:float32` and
  `:float64` buffers they are represented by the atoms `:nan`, `:infinity`
  and `:neg_infinity`: `unpack_primitive/3` and `primitive_at/3` return
  them (every NaN bit pattern reads as `:nan`), and `pack_primitive/2`
  accepts them (`:nan` is written as the canonical quiet NaN,
  `0x7FF8000000000000` / `0x7FC00000`).
  """

  import Bitwise

  @type primitive_kind ::
          :int8
          | :int16
          | :int32
          | :int64
          | :int128
          | :int256
          | :uint8
          | :uint16
          | :uint32
          | :uint64
          | :float32
          | :float64

  @typedoc "What a float slot holds: a finite float or one of the non-finite atoms."
  @type float_value :: float() | :nan | :infinity | :neg_infinity

  @alignment 8

  # {kind, bits, signed?}
  @int_kinds [
    int8: {8, true},
    int16: {16, true},
    int32: {32, true},
    int64: {64, true},
    int128: {128, true},
    int256: {256, true},
    uint8: {8, false},
    uint16: {16, false},
    uint32: {32, false},
    uint64: {64, false}
  ]

  # {kind, bits, largest finite magnitude, largest exactly-representable integer,
  #  quiet NaN, +infinity, -infinity (bit patterns)}
  @float_kinds [
    float32: {32, 3.402_823_466_385_288_6e38, 16_777_216, 0x7FC00000, 0x7F800000, 0xFF800000},
    float64:
      {64, 1.797_693_134_862_315_7e308, 9_007_199_254_740_992, 0x7FF8000000000000,
       0x7FF0000000000000, 0xFFF0000000000000}
  ]

  @popcount 0..255
            |> Enum.map(fn b -> Enum.sum(for i <- 0..7, do: b >>> i &&& 1) end)
            |> List.to_tuple()

  @compile {:inline, flag_bit: 1, present_bit: 1, bool_bit: 1, pick: 3, pick_bit: 5, valid: 3}

  ## ---------------------------------------------------------------------
  ## Validity bitmaps
  ## ---------------------------------------------------------------------

  @doc """
  Packs a list of `0 | 1 | true | false` flags into Arrow's LSB-first validity
  bitmap. Returns the bitmap *padded to a whole number of bytes* plus the null
  count.

      iex> {bitmap, null_count} = Arrow.Buffer.pack_validity([1, 0, 1, 1, 0])
      iex> null_count
      2
      iex> bitmap
      <<0b00001101::8>>
  """
  @spec pack_validity([0 | 1 | boolean()]) :: {binary(), non_neg_integer()}
  def pack_validity(flags) when is_list(flags), do: pack_flags(flags, <<>>, 0)

  @doc """
  Builds the validity bitmap of a list of values in which `nil` marks a
  null slot. Returns `{bitmap, null_count}`, with `nil` in place of the
  bitmap when there are no nulls.

      iex> Arrow.Buffer.validity_from_list([1, nil, 3])
      {<<0b00000101>>, 1}
      iex> Arrow.Buffer.validity_from_list([1, 2, 3])
      {nil, 0}
  """
  @spec validity_from_list([term()]) :: {binary() | nil, non_neg_integer()}
  def validity_from_list(values) when is_list(values) do
    case pack_present(values, <<>>, 0) do
      {_bitmap, 0} -> {nil, 0}
      packed -> packed
    end
  end

  @doc """
  Unpacks a validity bitmap into a list of `0 | 1` slots.

      iex> Arrow.Buffer.unpack_validity(<<0b00001101::8>>, 5)
      [1, 0, 1, 1, 0]
  """
  @spec unpack_validity(binary() | nil, non_neg_integer()) :: [0 | 1]
  def unpack_validity(nil, length), do: List.duplicate(1, length)
  def unpack_validity(bitmap, length), do: bits_to_list(bitmap, nil, length, 0, 1)

  @doc """
  True when slot `index` of a validity bitmap is valid. A `nil` bitmap
  means every slot is valid.

      iex> Arrow.Buffer.valid?(<<0b00000101>>, 1)
      false
  """
  @spec valid?(binary() | nil, non_neg_integer()) :: boolean()
  def valid?(nil, _index), do: true
  def valid?(bitmap, index), do: bit_at(bitmap, index) == 1

  @doc """
  Bit `index` (`0 | 1`) of an LSB-first bitmap.

      iex> Arrow.Buffer.bit_at(<<0b00000101>>, 2)
      1
  """
  @spec bit_at(binary(), non_neg_integer()) :: 0 | 1
  def bit_at(bitmap, index), do: :binary.at(bitmap, index >>> 3) >>> (index &&& 7) &&& 1

  @doc """
  The bits `offset..offset + length - 1` of an LSB-first bitmap, as a new
  bitmap starting at bit 0.

  When `offset` is a multiple of 8 the result is a zero-copy sub-binary,
  and bits past `length` in its last byte are whatever the source held.
  Otherwise the bits are shifted into a new binary whose trailing bits are
  zero.

      iex> Arrow.Buffer.slice_bitmap(<<0b11010110, 0b00000001>>, 1, 8)
      <<0b11101011>>
  """
  @spec slice_bitmap(binary(), non_neg_integer(), non_neg_integer()) :: binary()
  def slice_bitmap(_bitmap, _offset, 0), do: <<>>

  def slice_bitmap(bitmap, offset, length) when (offset &&& 7) == 0,
    do: binary_part(bitmap, offset >>> 3, (length + 7) >>> 3)

  def slice_bitmap(bitmap, offset, length) do
    shift = offset &&& 7
    in_bytes = (shift + length + 7) >>> 3
    out_bytes = (length + 7) >>> 3
    # A little-endian integer has bitmap bit `i` as its bit `i`, so the
    # whole shift is two bignum operations.
    <<bits::little-size(^in_bytes)-unit(8)>> = binary_part(bitmap, offset >>> 3, in_bytes)
    <<bits >>> shift &&& (1 <<< length) - 1::little-size(out_bytes)-unit(8)>>
  end

  @doc """
  The number of `1` bits among the first `length` bits of a bitmap.

      iex> Arrow.Buffer.count_set_bits(<<0b00001101>>, 3)
      2
  """
  @spec count_set_bits(binary(), non_neg_integer()) :: non_neg_integer()
  def count_set_bits(bitmap, length), do: count_bits(bitmap, length, 0)

  defp count_bits(_bitmap, 0, acc), do: acc

  defp count_bits(<<byte, rest::binary>>, n, acc) when n >= 8,
    do: count_bits(rest, n - 8, acc + elem(@popcount, byte))

  defp count_bits(<<byte, _::binary>>, n, acc),
    do: acc + elem(@popcount, byte &&& (1 <<< n) - 1)

  defp count_bits(_bitmap, _n, _acc), do: raise(ArgumentError, "bitmap is too short")

  ## ---------------------------------------------------------------------
  ## Bool values (also a bitmap)
  ## ---------------------------------------------------------------------

  @doc """
  Packs a list of `0 | 1 | true | false` into a Bool *values* bitmap. Slots
  whose validity bit is 0 may carry any value; callers typically pass `0`.

      iex> Arrow.Buffer.pack_bool_values([true, false, true, true])
      <<0b00001101::8>>
  """
  @spec pack_bool_values([0 | 1 | boolean()]) :: binary()
  def pack_bool_values(values) when is_list(values) do
    {bitmap, _zeros} = pack_flags(values, <<>>, 0)
    bitmap
  end

  @doc """
  Packs a list of `true | false | nil` into a Bool *values* bitmap, `nil`
  (a null slot) packing as a `0` bit. Raises `ArgumentError` naming the
  slot for anything else.

      iex> Arrow.Buffer.pack_bools([true, nil, true, true])
      <<0b00001101::8>>
  """
  @spec pack_bools([boolean() | nil]) :: binary()
  def pack_bools(values) when is_list(values) do
    {bitmap, _zeros} = pack_strict_bools(values, <<>>, 0)
    bitmap
  catch
    {:arrow_bad_slot, bad} ->
      index = Enum.find_index(values, &(&1 === bad))
      raise ArgumentError, "slot #{index}: #{inspect(bad)} is not a boolean"
  end

  @doc """
  Unpacks a Bool values bitmap into a list of `0 | 1`.
  """
  @spec unpack_bool_values(binary(), non_neg_integer()) :: [0 | 1]
  def unpack_bool_values(bitmap, length), do: bits_to_list(bitmap, nil, length, 0, 1)

  @doc """
  Unpacks a Bool values bitmap into `true | false`, with `nil` where the
  `validity` bitmap (which may be `nil`) marks a null.

      iex> Arrow.Buffer.unpack_bools(<<0b00000101>>, <<0b00000110>>, 3)
      [nil, false, true]
  """
  @spec unpack_bools(binary(), binary() | nil, non_neg_integer()) :: [boolean() | nil]
  def unpack_bools(bitmap, validity, length),
    do: bits_to_list(bitmap, validity, length, false, true)

  ## ---------------------------------------------------------------------
  ## Fixed-width primitive values
  ## ---------------------------------------------------------------------

  @doc """
  Packs a list of numeric values into a little-endian fixed-width buffer.

  `kind` is one of the atoms in `t:primitive_kind/0`: `:int*` kinds pack
  signed integers, `:uint*` unsigned, `:float32` and `:float64` IEEE
  floats. Float kinds take floats, the atoms `:nan`, `:infinity` and
  `:neg_infinity`, and integers that a float of that width holds exactly.
  `nil` (a null slot) packs as zero.

  Raises `ArgumentError` naming the slot when a value is of the wrong type
  or does not fit the kind.

      iex> Arrow.Buffer.pack_primitive([1, 2, 3], :int32)
      <<1::little-signed-32, 2::little-signed-32, 3::little-signed-32>>
      iex> Arrow.Buffer.pack_primitive([1.5, :infinity], :float32)
      <<0, 0, 192, 63, 0, 0, 128, 127>>
      iex> Arrow.Buffer.pack_primitive([1, 300], :uint8)
      ** (ArgumentError) slot 1: 300 is not a valid :uint8 value
  """
  @spec pack_primitive([integer() | float_value() | nil], primitive_kind()) :: binary()
  def pack_primitive(values, kind) when is_list(values) do
    do_pack(kind, values)
  catch
    {:arrow_bad_slot, rest} ->
      bad = if is_list(rest), do: hd(rest), else: rest

      raise ArgumentError,
            "slot #{length(values) - proper_length(rest, 0)}: " <>
              "#{inspect(bad)} is not a valid #{inspect(kind)} value"
  end

  @doc """
  Unpacks the first `length` slots of a fixed-width buffer into a list of
  values. Non-finite floats come back as `:nan`, `:infinity` and
  `:neg_infinity`. Raises `ArgumentError` when the buffer is too short.

      iex> Arrow.Buffer.unpack_primitive(<<1::little-signed-32,
      ...>                                  2::little-signed-32,
      ...>                                  3::little-signed-32>>, :int32, 3)
      [1, 2, 3]
  """
  @spec unpack_primitive(binary(), primitive_kind(), non_neg_integer()) ::
          [integer() | float_value()]
  def unpack_primitive(binary, kind, length), do: unpack_primitive(binary, kind, length, nil)

  @doc """
  Like `unpack_primitive/3`, with `nil` where the `validity` bitmap (which
  may be `nil`) marks a null. The bitmap is applied in the same pass.

      iex> Arrow.Buffer.unpack_primitive(<<1, 2, 3>>, :uint8, 3, <<0b00000101>>)
      [1, nil, 3]
  """
  @spec unpack_primitive(binary(), primitive_kind(), non_neg_integer(), binary() | nil) ::
          [integer() | float_value() | nil]
  # A zero-length buffer may still carry alignment padding, so accept
  # any binary at length 0.
  def unpack_primitive(_binary, _kind, 0, _validity), do: []

  def unpack_primitive(binary, kind, length, validity) when length > 0,
    do: do_unpack(kind, binary, validity, length)

  @doc """
  The value of slot `index` of a fixed-width buffer, in constant time.

      iex> Arrow.Buffer.primitive_at(<<1::little-16, 2::little-16>>, :int16, 1)
      2
  """
  @spec primitive_at(binary(), primitive_kind(), non_neg_integer()) :: integer() | float_value()
  def primitive_at(binary, kind, index)

  for {kind, {bits, signed}} <- @int_kinds do
    pack = :"pack_#{kind}"
    unpack = :"unpack_#{kind}"
    min = if signed, do: -(1 <<< (bits - 1)), else: 0
    max = if signed, do: (1 <<< (bits - 1)) - 1, else: (1 <<< bits) - 1

    defp do_pack(unquote(kind), values), do: unquote(pack)(values, <<>>)

    defp do_unpack(unquote(kind), binary, nil, n), do: unquote(unpack)(binary, n)

    defp do_unpack(unquote(kind), binary, validity, n),
      do: unquote(unpack)(binary, validity, 0, n)

    defp unquote(pack)([v | t], acc)
         when is_integer(v) and v >= unquote(min) and v <= unquote(max),
         do: unquote(pack)(t, <<acc::binary, v::little-size(unquote(bits))>>)

    defp unquote(pack)([nil | t], acc),
      do: unquote(pack)(t, <<acc::binary, 0::size(unquote(bits))>>)

    defp unquote(pack)([], acc), do: acc
    defp unquote(pack)(rest, _acc), do: throw({:arrow_bad_slot, rest})

    # Each unpacker comes in two forms: without a validity bitmap, and
    # with one applied in the same pass. Both build the list on the way
    # back up the recursion, so there is no accumulator to reverse; the
    # form without a bitmap makes no calls and so keeps a one-word frame.
    if signed do
      defp unquote(unpack)(<<v::little-signed-size(unquote(bits)), rest::binary>>, n) when n > 0,
        do: [v | unquote(unpack)(rest, n - 1)]

      defp unquote(unpack)(<<v::little-signed-size(unquote(bits)), rest::binary>>, validity, i, n)
           when i < n,
           do: [valid(validity, i, v) | unquote(unpack)(rest, validity, i + 1, n)]

      def primitive_at(binary, unquote(kind), index) do
        case binary do
          <<_::binary-size(^index)-unit(unquote(bits)), v::little-signed-size(unquote(bits)),
            _::binary>> ->
            v

          _ ->
            short!(unquote(kind))
        end
      end
    else
      defp unquote(unpack)(<<v::little-unsigned-size(unquote(bits)), rest::binary>>, n)
           when n > 0,
           do: [v | unquote(unpack)(rest, n - 1)]

      defp unquote(unpack)(
             <<v::little-unsigned-size(unquote(bits)), rest::binary>>,
             validity,
             i,
             n
           )
           when i < n,
           do: [valid(validity, i, v) | unquote(unpack)(rest, validity, i + 1, n)]

      def primitive_at(binary, unquote(kind), index) do
        case binary do
          <<_::binary-size(^index)-unit(unquote(bits)), v::little-unsigned-size(unquote(bits)),
            _::binary>> ->
            v

          _ ->
            short!(unquote(kind))
        end
      end
    end

    defp unquote(unpack)(_binary, 0), do: []
    defp unquote(unpack)(_binary, _n), do: short!(unquote(kind))
    defp unquote(unpack)(_binary, _validity, n, n), do: []
    defp unquote(unpack)(_binary, _validity, _i, _n), do: short!(unquote(kind))
  end

  for {kind, {bits, max_finite, max_int, nan, inf, neg_inf}} <- @float_kinds do
    pack = :"pack_#{kind}"
    unpack = :"unpack_#{kind}"
    nonfinite = :"nonfinite_#{kind}"

    defp do_pack(unquote(kind), values), do: unquote(pack)(values, <<>>)

    defp do_unpack(unquote(kind), binary, nil, n), do: unquote(unpack)(binary, n)

    defp do_unpack(unquote(kind), binary, validity, n),
      do: unquote(unpack)(binary, validity, 0, n)

    # The common case first: a finite float that fits the width.
    defp unquote(pack)([v | t], acc)
         when is_float(v) and v >= unquote(-max_finite) and v <= unquote(max_finite),
         do: unquote(pack)(t, <<acc::binary, v::little-float-size(unquote(bits))>>)

    defp unquote(pack)([v | t], acc)
         when is_integer(v) and v >= unquote(-max_int) and v <= unquote(max_int),
         do: unquote(pack)(t, <<acc::binary, v::little-float-size(unquote(bits))>>)

    defp unquote(pack)([nil | t], acc),
      do: unquote(pack)(t, <<acc::binary, 0::size(unquote(bits))>>)

    defp unquote(pack)([:nan | t], acc),
      do: unquote(pack)(t, <<acc::binary, unquote(nan)::little-size(unquote(bits))>>)

    defp unquote(pack)([:infinity | t], acc),
      do: unquote(pack)(t, <<acc::binary, unquote(inf)::little-size(unquote(bits))>>)

    defp unquote(pack)([:neg_infinity | t], acc),
      do: unquote(pack)(t, <<acc::binary, unquote(neg_inf)::little-size(unquote(bits))>>)

    defp unquote(pack)([], acc), do: acc
    defp unquote(pack)(rest, _acc), do: throw({:arrow_bad_slot, rest})

    # Finite values match the float segment; NaN and the infinities do
    # not, and fall through to the clause that reads the raw bits.
    defp unquote(unpack)(<<v::little-float-size(unquote(bits)), rest::binary>>, n) when n > 0,
      do: [v | unquote(unpack)(rest, n - 1)]

    defp unquote(unpack)(<<raw::little-size(unquote(bits)), rest::binary>>, n) when n > 0,
      do: [unquote(nonfinite)(raw) | unquote(unpack)(rest, n - 1)]

    defp unquote(unpack)(<<v::little-float-size(unquote(bits)), rest::binary>>, validity, i, n)
         when i < n,
         do: [valid(validity, i, v) | unquote(unpack)(rest, validity, i + 1, n)]

    defp unquote(unpack)(<<raw::little-size(unquote(bits)), rest::binary>>, validity, i, n)
         when i < n do
      [valid(validity, i, unquote(nonfinite)(raw)) | unquote(unpack)(rest, validity, i + 1, n)]
    end

    defp unquote(unpack)(_binary, 0), do: []
    defp unquote(unpack)(_binary, _n), do: short!(unquote(kind))
    defp unquote(unpack)(_binary, _validity, n, n), do: []
    defp unquote(unpack)(_binary, _validity, _i, _n), do: short!(unquote(kind))

    def primitive_at(binary, unquote(kind), index) do
      case binary do
        <<_::binary-size(^index)-unit(unquote(bits)), v::little-float-size(unquote(bits)),
          _::binary>> ->
          v

        <<_::binary-size(^index)-unit(unquote(bits)), raw::little-size(unquote(bits)), _::binary>> ->
          unquote(nonfinite)(raw)

        _ ->
          short!(unquote(kind))
      end
    end

    defp unquote(nonfinite)(unquote(inf)), do: :infinity
    defp unquote(nonfinite)(unquote(neg_inf)), do: :neg_infinity
    defp unquote(nonfinite)(_nan), do: :nan
  end

  @spec short!(primitive_kind()) :: no_return()
  defp short!(kind),
    do: raise(ArgumentError, "#{inspect(kind)} buffer is too short for the array length")

  defp proper_length([_ | t], n), do: proper_length(t, n + 1)
  defp proper_length(_, n), do: n

  ## ---------------------------------------------------------------------
  ## Applying validity
  ## ---------------------------------------------------------------------

  @doc """
  Reverses `reversed` — the `length` slot values of a column, last slot
  first — while putting `nil` where the `validity` bitmap marks a null.

  This is the last step of the unpacking loops that cons their values
  onto an accumulator: it turns the accumulator into the result without
  an intermediate list of flags.

      iex> Arrow.Buffer.reverse_with_validity([:c, :b, :a], <<0b00000101>>, 3)
      [:a, nil, :c]
  """
  @spec reverse_with_validity([term()], binary() | nil, non_neg_integer()) :: [term()]
  def reverse_with_validity(reversed, nil, _length), do: :lists.reverse(reversed)

  def reverse_with_validity(reversed, validity, length) do
    bytes = length >>> 3

    case length &&& 7 do
      0 ->
        rev_valid(reversed, validity, bytes - 1, [])

      tail ->
        byte = :binary.at(validity, bytes)
        {reversed, acc} = rev_valid_tail(reversed, byte, tail - 1, [])
        rev_valid(reversed, validity, bytes - 1, acc)
    end
  end

  defp rev_valid_tail(reversed, _byte, -1, acc), do: {reversed, acc}

  defp rev_valid_tail([v | t], byte, bit, acc),
    do: rev_valid_tail(t, byte, bit - 1, [pick(byte, 1 <<< bit, v) | acc])

  defp rev_valid(_reversed, _validity, -1, acc), do: acc

  defp rev_valid([h, g, f, e, d, c, b, a | t], validity, index, acc) do
    case :binary.at(validity, index) do
      0xFF ->
        rev_valid(t, validity, index - 1, [a, b, c, d, e, f, g, h | acc])

      byte ->
        rev_valid(t, validity, index - 1, [
          pick(byte, 1, a),
          pick(byte, 2, b),
          pick(byte, 4, c),
          pick(byte, 8, d),
          pick(byte, 16, e),
          pick(byte, 32, f),
          pick(byte, 64, g),
          pick(byte, 128, h)
          | acc
        ])
    end
  end

  # `value`, or nil when slot `index` is null.
  defp valid(validity, index, value) do
    if (:binary.at(validity, index >>> 3) >>> (index &&& 7) &&& 1) == 1, do: value, else: nil
  end

  defp pick(byte, mask, value), do: if((byte &&& mask) == 0, do: nil, else: value)

  ## ---------------------------------------------------------------------
  ## Offset buffers (variable-binary / list)
  ## ---------------------------------------------------------------------

  @doc """
  Builds an `int32` offsets buffer from a list of per-slot byte lengths.

  The returned buffer has `length(byte_lengths) + 1` entries, starting at `0`
  and ending at the sum. Raises `ArgumentError` when the sum does not fit
  an `int32`.

      iex> Arrow.Buffer.pack_int32_offsets([3, 2, 0])
      <<0::little-signed-32, 3::little-signed-32,
        5::little-signed-32, 5::little-signed-32>>
  """
  @spec pack_int32_offsets([non_neg_integer()]) :: binary()
  def pack_int32_offsets(lengths) when is_list(lengths) do
    {offsets, last} = pack_offsets32(lengths, 0, <<0::32>>)

    if last > 0x7FFFFFFF do
      raise ArgumentError,
            "offsets up to #{last} do not fit 32 bits; use a large_* type"
    end

    offsets
  end

  defp pack_offsets32([len | t], sum, acc) when is_integer(len) and len >= 0,
    do: pack_offsets32(t, sum + len, <<acc::binary, sum + len::little-32>>)

  defp pack_offsets32([], sum, acc), do: {acc, sum}

  @doc """
  Unpacks an `int32` offsets buffer of `length + 1` entries.
  """
  @spec unpack_int32_offsets(binary(), non_neg_integer()) :: [integer()]
  def unpack_int32_offsets(binary, length),
    do: unpack_int32(binary, length + 1)

  @doc """
  Slices a variable-length value buffer using a list of `int32` offsets,
  returning one binary per slot.

      iex> offs = Arrow.Buffer.pack_int32_offsets([1, 2, 0, 3])
      iex> Arrow.Buffer.slice_variable(offs, "abcdef", 4)
      ["a", "bc", "", "def"]
  """
  @spec slice_variable(binary(), binary(), non_neg_integer()) :: [binary()]
  def slice_variable(offsets, values, length), do: slice_variable(offsets, values, length, nil)

  @doc """
  Like `slice_variable/3`, with `nil` where the `validity` bitmap (which
  may be `nil`) marks a null.
  """
  @spec slice_variable(binary(), binary(), non_neg_integer(), binary() | nil) ::
          [binary() | nil]
  def slice_variable(_offsets, _values, 0, _validity), do: []

  def slice_variable(<<first::little-signed-32, rest::binary>>, values, length, nil),
    do: slices32(rest, values, first, length)

  def slice_variable(<<first::little-signed-32, rest::binary>>, values, length, validity),
    do: slices32(rest, values, first, validity, 0, length)

  def slice_variable(_offsets, _values, _length, _validity), do: short!(:int32)

  defp slices32(_offsets, _values, _from, 0), do: []

  defp slices32(<<to::little-signed-32, rest::binary>>, values, from, n),
    do: [binary_part(values, from, to - from) | slices32(rest, values, to, n - 1)]

  defp slices32(_offsets, _values, _from, _n), do: short!(:int32)

  defp slices32(_offsets, _values, _from, _validity, n, n), do: []

  defp slices32(<<to::little-signed-32, rest::binary>>, values, from, validity, i, n) do
    slot = valid(validity, i, binary_part(values, from, to - from))
    [slot | slices32(rest, values, to, validity, i + 1, n)]
  end

  defp slices32(_offsets, _values, _from, _validity, _i, _n), do: short!(:int32)

  @doc """
  `int64` analogue of `pack_int32_offsets/1`, used by `LargeUtf8`,
  `LargeBinary`, and `LargeList`.
  """
  @spec pack_int64_offsets([non_neg_integer()]) :: binary()
  def pack_int64_offsets(lengths) when is_list(lengths), do: pack_offsets64(lengths, 0, <<0::64>>)

  defp pack_offsets64([len | t], sum, acc) when is_integer(len) and len >= 0,
    do: pack_offsets64(t, sum + len, <<acc::binary, sum + len::little-64>>)

  defp pack_offsets64([], _sum, acc), do: acc

  @doc "Unpacks an `int64` offsets buffer of `length + 1` entries."
  @spec unpack_int64_offsets(binary(), non_neg_integer()) :: [integer()]
  def unpack_int64_offsets(binary, length),
    do: unpack_int64(binary, length + 1)

  @doc """
  `int64` analogue of `slice_variable/3`, used by `LargeUtf8` and
  `LargeBinary`.
  """
  @spec slice_variable_large(binary(), binary(), non_neg_integer()) :: [binary()]
  def slice_variable_large(offsets, values, length),
    do: slice_variable_large(offsets, values, length, nil)

  @doc """
  Like `slice_variable_large/3`, with `nil` where the `validity` bitmap
  (which may be `nil`) marks a null.
  """
  @spec slice_variable_large(binary(), binary(), non_neg_integer(), binary() | nil) ::
          [binary() | nil]
  def slice_variable_large(_offsets, _values, 0, _validity), do: []

  def slice_variable_large(<<first::little-signed-64, rest::binary>>, values, length, nil),
    do: slices64(rest, values, first, length)

  def slice_variable_large(<<first::little-signed-64, rest::binary>>, values, length, validity),
    do: slices64(rest, values, first, validity, 0, length)

  def slice_variable_large(_offsets, _values, _length, _validity), do: short!(:int64)

  defp slices64(_offsets, _values, _from, 0), do: []

  defp slices64(<<to::little-signed-64, rest::binary>>, values, from, n),
    do: [binary_part(values, from, to - from) | slices64(rest, values, to, n - 1)]

  defp slices64(_offsets, _values, _from, _n), do: short!(:int64)

  defp slices64(_offsets, _values, _from, _validity, n, n), do: []

  defp slices64(<<to::little-signed-64, rest::binary>>, values, from, validity, i, n) do
    slot = valid(validity, i, binary_part(values, from, to - from))
    [slot | slices64(rest, values, to, validity, i + 1, n)]
  end

  defp slices64(_offsets, _values, _from, _validity, _i, _n), do: short!(:int64)

  ## ---------------------------------------------------------------------
  ## Alignment
  ## ---------------------------------------------------------------------

  @doc """
  Pads `binary` with zero bytes up to the next multiple of `alignment` bytes
  (default 8). Used at IPC body buffer boundaries.

      iex> Arrow.Buffer.pad_to_alignment(<<1, 2, 3>>)
      <<1, 2, 3, 0, 0, 0, 0, 0>>
  """
  @spec pad_to_alignment(binary(), pos_integer()) :: binary()
  def pad_to_alignment(binary, alignment \\ @alignment) do
    pad = padding_size(byte_size(binary), alignment)
    binary <> <<0::size(pad * 8)>>
  end

  @doc "Returns the number of pad bytes needed to reach the next alignment boundary."
  @spec padding_size(non_neg_integer(), pos_integer()) :: non_neg_integer()
  def padding_size(size, alignment \\ @alignment) do
    rem = rem(size, alignment)
    if rem == 0, do: 0, else: alignment - rem
  end

  ## ---------------------------------------------------------------------
  ## Internal bitmap helpers
  ## ---------------------------------------------------------------------

  # Three bitmap packers, differing only in how a list element becomes a
  # bit: validity flags, "is not nil", and Bool values. Each takes eight
  # elements per step and appends one byte; the result is
  # `{bitmap, number_of_zero_bits}`.
  for {loop, bit} <- [
        pack_flags: :flag_bit,
        pack_present: :present_bit,
        pack_strict_bools: :bool_bit
      ] do
    tail = :"#{loop}_tail"

    defp unquote(loop)([a, b, c, d, e, f, g, h | t], acc, zeros) do
      a = unquote(bit)(a)
      b = unquote(bit)(b)
      c = unquote(bit)(c)
      d = unquote(bit)(d)
      e = unquote(bit)(e)
      f = unquote(bit)(f)
      g = unquote(bit)(g)
      h = unquote(bit)(h)

      byte =
        a ||| b <<< 1 ||| c <<< 2 ||| d <<< 3 ||| e <<< 4 ||| f <<< 5 ||| g <<< 6 ||| h <<< 7

      unquote(loop)(t, <<acc::binary, byte>>, zeros + 8 - (a + b + c + d + e + f + g + h))
    end

    defp unquote(loop)([], acc, zeros), do: {acc, zeros}
    defp unquote(loop)(rest, acc, zeros), do: unquote(tail)(rest, acc, zeros, 0, 0)

    defp unquote(tail)([v | t], acc, zeros, byte, shift) do
      bit = unquote(bit)(v)
      unquote(tail)(t, acc, zeros + 1 - bit, byte ||| bit <<< shift, shift + 1)
    end

    defp unquote(tail)([], acc, zeros, byte, _shift), do: {<<acc::binary, byte>>, zeros}
  end

  defp flag_bit(1), do: 1
  defp flag_bit(0), do: 0
  defp flag_bit(true), do: 1
  defp flag_bit(false), do: 0

  defp present_bit(nil), do: 0
  defp present_bit(_), do: 1

  defp bool_bit(true), do: 1
  defp bool_bit(false), do: 0
  defp bool_bit(nil), do: 0
  defp bool_bit(other), do: throw({:arrow_bad_slot, other})

  # Bits of `bitmap` as a list of `zero | one`, with nil where `validity`
  # (if any) has a 0. Walks both bitmaps from the last byte to the first,
  # so the list is built in order with no reversal.
  defp bits_to_list(_bitmap, _validity, 0, _zero, _one), do: []

  defp bits_to_list(bitmap, validity, length, zero, one) do
    last = (length - 1) >>> 3
    byte = :binary.at(bitmap, last)
    valid = validity_byte(validity, last)
    acc = bits_tail(byte, valid, length - 1 &&& 7, zero, one, [])
    bits_bytes(bitmap, validity, last - 1, zero, one, acc)
  end

  defp bits_tail(_byte, _valid, -1, _zero, _one, acc), do: acc

  defp bits_tail(byte, valid, bit, zero, one, acc),
    do: bits_tail(byte, valid, bit - 1, zero, one, [pick_bit(byte, valid, bit, zero, one) | acc])

  defp bits_bytes(_bitmap, _validity, -1, _zero, _one, acc), do: acc

  defp bits_bytes(bitmap, validity, index, zero, one, acc) do
    byte = :binary.at(bitmap, index)
    valid = validity_byte(validity, index)

    bits_bytes(bitmap, validity, index - 1, zero, one, [
      pick_bit(byte, valid, 0, zero, one),
      pick_bit(byte, valid, 1, zero, one),
      pick_bit(byte, valid, 2, zero, one),
      pick_bit(byte, valid, 3, zero, one),
      pick_bit(byte, valid, 4, zero, one),
      pick_bit(byte, valid, 5, zero, one),
      pick_bit(byte, valid, 6, zero, one),
      pick_bit(byte, valid, 7, zero, one)
      | acc
    ])
  end

  defp validity_byte(nil, _index), do: 0xFF
  defp validity_byte(validity, index), do: :binary.at(validity, index)

  defp pick_bit(byte, valid, bit, zero, one) do
    cond do
      (valid >>> bit &&& 1) == 0 -> nil
      (byte >>> bit &&& 1) == 0 -> zero
      true -> one
    end
  end
end
