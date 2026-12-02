# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.Ipc.Compression do
  # Decode side of Arrow IPC body compression (`BodyCompressionMethod.BUFFER`).
  #
  # Every buffer of a compressed body is compressed on its own. Its bytes are
  # an 8-byte little-endian int64 uncompressed length followed by the
  # compressed data; a length of -1 means the rest of the buffer is stored
  # as-is, and zero-length buffers carry no prefix at all.
  #
  # decompress_body/3 turns such a body into a plain one: an 8-byte-aligned
  # binary plus rewritten buffer descriptors that Arrow.Ipc.Body can consume
  # unchanged.
  #
  # Codecs:
  #
  # - LZ4_FRAME: pure-Elixir LZ4 frame decoder (below). Supports
  #   block-independent and block-linked frames, compressed and stored
  #   blocks, the optional content size, header / block / content xxHash32
  #   checksums (all verified), concatenated frames and skippable frames.
  #   Frames that need an external dictionary (dictionary id) and the legacy
  #   frame format are rejected.
  # - ZSTD: OTP's :zstd module (OTP 28+), reached through its streaming API
  #   so the output stays bounded. On an OTP without :zstd a buffer that is
  #   actually ZSTD-compressed raises Arrow.DecodeError (kind :unsupported).
  #
  # Memory: the new body is one binary grown by appending (the runtime's
  # binary-append optimisation), and LZ4 matches are copied straight out of
  # it, so nothing is decompressed into a side buffer first. Live data peaks
  # at the compressed body (owned by the caller) plus the uncompressed body.
  # On top of that the runtime over-allocates a growing binary (it roughly
  # doubles the capacity on each reallocation, and trims it when the owning
  # process is next garbage collected), and superseded copies can linger
  # until that collection too.
  # Buffers stored uncompressed (-1) are copied into the new body, with one
  # exception: when no buffer of the batch is actually compressed the
  # original body is returned untouched and the descriptors simply skip the
  # 8-byte prefixes (zero copy).
  #
  # Hostile input: output never grows past the uncompressed length declared
  # in a buffer's prefix (ZSTD may overshoot by one 128 KiB output chunk
  # before it is noticed), nothing is allocated from a declared length, and
  # every malformed input raises Arrow.DecodeError (kind :malformed).
  @moduledoc false

  import Bitwise

  # :zstd only exists on OTP 28+; calls are guarded by zstd_available?/0.
  @compile {:no_warn_undefined, :zstd}

  @type buffer_desc :: %{offset: non_neg_integer(), length: non_neg_integer()}

  @typedoc """
  What a decoded `RecordBatch` table carries in its `compression` field:
  `nil` (uncompressed), or a `BodyCompression` table. A bare codec atom is
  accepted as well and implies the `BUFFER` method.
  """
  @type compression :: nil | atom() | %{codec: atom() | nil, method: atom() | nil}

  @lz4_magic 0x184D2204
  @lz4_legacy_magic 0x184C2102
  # LZ4 cannot expand by more than a factor of 255.
  @lz4_max_ratio 255

  @mask32 0xFFFFFFFF
  @prime1 2_654_435_761
  @prime2 2_246_822_519
  @prime3 3_266_489_917
  @prime4 668_265_263
  @prime5 374_761_393

  ## ---------------------------------------------------------------------
  ## Entry point
  ## ---------------------------------------------------------------------

  @doc """
  Decompresses an IPC message body.

  Takes the batch's compression (see `t:compression/0`), its buffer
  descriptors and the body bytes; returns `{descriptors, body}` describing
  an uncompressed, 8-byte-aligned body. With `nil` both are returned as
  given.

  `max_size` bounds the uncompressed body: the buffers' declared
  uncompressed lengths are added up before anything is decompressed, and
  no buffer is allowed to grow past its declared length, so a body that
  would exceed the limit costs nothing.

  Raises `Arrow.DecodeError`: kind `:unsupported` for an unknown codec or
  method, an LZ4 frame that needs a dictionary, ZSTD on an OTP release
  without `:zstd`, or a body larger than `max_size`; kind `:malformed`
  for everything else.
  """
  @spec decompress_body(compression(), [buffer_desc()], binary(), pos_integer() | :infinity) ::
          {[buffer_desc()], binary()}
  def decompress_body(compression, descriptors, body, max_size \\ :infinity)

  def decompress_body(nil, descriptors, body, _max_size), do: {descriptors, body}

  def decompress_body(%{codec: codec, method: method}, descriptors, body, max_size) do
    if method != :BUFFER, do: unsupported("body compression method #{inspect(method)}")
    decompress_buffers(codec, descriptors, body, max_size)
  end

  def decompress_body(codec, descriptors, body, max_size),
    do: decompress_buffers(codec, descriptors, body, max_size)

  @doc """
  Whether ZSTD-compressed buffers can be decoded on this runtime.
  """
  @spec zstd_available?() :: boolean()
  def zstd_available?() do
    Code.ensure_loaded?(:zstd) and function_exported?(:zstd, :stream, 2)
  end

  ## ---------------------------------------------------------------------
  ## Buffers
  ## ---------------------------------------------------------------------

  defp decompress_buffers(codec, descriptors, body, max_size)
       when codec in [:LZ4_FRAME, :ZSTD] and is_list(descriptors) and is_binary(body) do
    buffers = Enum.map(descriptors, &classify(&1, body))

    if Enum.any?(buffers, &match?({:compressed, _, _, _}, &1)) do
      check_size!(buffers, max_size)

      if codec == :ZSTD and not zstd_available?() do
        unsupported("ZSTD body compression (needs the :zstd module of OTP 28 or later)")
      end

      {done, new_body} =
        Enum.reduce(buffers, {[], <<>>}, fn buffer, {done, acc} ->
          start = byte_size(acc)
          acc = append_buffer(buffer, codec, body, acc)
          {[%{offset: start, length: byte_size(acc) - start} | done], pad8(acc)}
        end)

      {Enum.reverse(done), new_body}
    else
      {Enum.map(buffers, &stored_desc/1), body}
    end
  end

  defp decompress_buffers(codec, _descriptors, _body, _max_size) do
    unsupported("body compression codec #{inspect(codec)}")
  end

  defp check_size!(_buffers, :infinity), do: :ok

  defp check_size!(buffers, max_size) do
    total =
      Enum.reduce(buffers, 0, fn
        :empty, sum -> sum
        {:stored, _offset, length}, sum -> sum + length
        {:compressed, _offset, _length, size}, sum -> sum + size
      end)

    if total > max_size do
      unsupported(
        "a message body of #{total} bytes once decompressed, which exceeds the decoder's " <>
          ":max_message_size of #{max_size} bytes"
      )
    end
  end

  defp classify(%{length: 0}, _body), do: :empty

  defp classify(%{offset: offset, length: length}, body)
       when is_integer(offset) and is_integer(length) and offset >= 0 and length >= 8 and
              offset + length <= byte_size(body) do
    case binary_part(body, offset, 8) do
      <<-1::64-signed-little>> ->
        {:stored, offset + 8, length - 8}

      <<size::64-signed-little>> when size >= 0 ->
        {:compressed, offset + 8, length - 8, size}

      <<size::64-signed-little>> ->
        malformed("compressed buffer declares uncompressed length #{size}")
    end
  end

  defp classify(desc, body) do
    malformed(
      "compressed buffer #{inspect(desc)} has no room for its length prefix " <>
        "or lies outside the #{byte_size(body)}-byte body"
    )
  end

  defp stored_desc(:empty), do: %{offset: 0, length: 0}
  defp stored_desc({:stored, offset, length}), do: %{offset: offset, length: length}

  defp append_buffer(:empty, _codec, _body, acc), do: acc

  defp append_buffer({:stored, offset, length}, _codec, body, acc) do
    <<acc::binary, binary_part(body, offset, length)::binary>>
  end

  defp append_buffer({:compressed, offset, length, size}, codec, body, acc) do
    limit = byte_size(acc) + size
    acc = decompress(codec, binary_part(body, offset, length), acc, limit, size)

    if byte_size(acc) != limit do
      malformed(
        "compressed buffer declares #{size} uncompressed bytes " <>
          "but holds #{size - (limit - byte_size(acc))}"
      )
    end

    acc
  end

  defp decompress(:LZ4_FRAME, data, _acc, _limit, size)
       when size > byte_size(data) * @lz4_max_ratio do
    malformed(
      "compressed buffer declares #{size} uncompressed bytes, " <>
        "more than #{byte_size(data)} bytes of LZ4 can hold"
    )
  end

  defp decompress(:LZ4_FRAME, data, acc, limit, _size), do: lz4_frames(data, acc, limit)
  defp decompress(:ZSTD, data, acc, limit, _size), do: zstd(data, acc, limit)

  defp pad8(acc) do
    case rem(byte_size(acc), 8) do
      0 -> acc
      r -> <<acc::binary, 0::size((8 - r) * 8)>>
    end
  end

  ## ---------------------------------------------------------------------
  ## ZSTD (OTP 28+)
  ## ---------------------------------------------------------------------

  @doc """
  Decompresses ZSTD `data`, appending the result to `acc`.

  Raises `Arrow.DecodeError` (kind `:malformed`) on corrupt input or as
  soon as `acc` would grow past `limit` bytes. Truncated input is not an
  error here: it yields fewer bytes, which the caller notices. Only
  callable when `zstd_available?/0` is true.
  """
  @spec zstd(binary(), binary(), non_neg_integer()) :: binary()
  def zstd(data, acc, limit) when is_binary(data) and is_binary(acc) do
    {:ok, ctx} = :zstd.context(:decompress)

    try do
      zstd_stream(ctx, data, acc, limit)
    rescue
      e in [ErlangError, ArgumentError] -> malformed("ZSTD: " <> Exception.message(e))
    after
      :zstd.close(ctx)
    end
  end

  # :zstd.stream/2 hands back at most one output chunk (128 KiB) per call,
  # which is what keeps a decompression bomb from being inflated in one go.
  # Once the input is used up it is called with empty input until nothing
  # more comes out, in case output was still pending.
  defp zstd_stream(ctx, data, acc, limit) do
    case :zstd.stream(ctx, data) do
      {:continue, rest, out} -> zstd_stream(ctx, rest, zstd_append(acc, out, limit), limit)
      {_, <<>>} -> acc
      {_, out} -> zstd_stream(ctx, <<>>, zstd_append(acc, out, limit), limit)
    end
  end

  defp zstd_append(acc, out, limit) when byte_size(acc) + byte_size(out) <= limit,
    do: <<acc::binary, out::binary>>

  defp zstd_append(_acc, _out, _limit), do: too_long()

  ## ---------------------------------------------------------------------
  ## LZ4 frame format
  ## ---------------------------------------------------------------------

  @doc """
  Decodes the LZ4 frame(s) in `data`, appending the content to `acc`.

  `limit` is the largest size `acc` may reach. Raises `Arrow.DecodeError`
  on malformed input or when the content would exceed `limit`.
  """
  @spec lz4_frames(binary(), binary(), non_neg_integer()) :: binary()
  def lz4_frames(<<>>, acc, _limit), do: acc

  def lz4_frames(<<@lz4_magic::32-little, flg, bd, rest::binary>>, acc, limit)
      when flg >>> 6 == 1 and (flg &&& 0x02) == 0 and (bd &&& 0x8F) == 0 and bd >= 0x40 do
    if (flg &&& 0x01) != 0, do: unsupported("LZ4 frame that requires a dictionary")

    size_len = if (flg &&& 0x08) == 0, do: 0, else: 8

    case rest do
      <<desc::binary-size(^size_len), hc, rest::binary>> ->
        if hc != (xxh32(<<flg, bd, desc::binary>>) >>> 8 &&& 0xFF) do
          malformed("LZ4 frame header checksum mismatch")
        end

        frame = %{
          start: byte_size(acc),
          flg: flg,
          block_max: 1 <<< (8 + 2 * (bd >>> 4)),
          content_size: lz4_content_size(desc)
        }

        {rest, acc} = lz4_blocks(rest, acc, limit, frame)
        lz4_frames(rest, acc, limit)

      _ ->
        truncated()
    end
  end

  # Skippable frame: user data, carries no content.
  def lz4_frames(<<magic::32-little, size::32-little, rest::binary>>, acc, limit)
      when magic >>> 4 == 0x184D2A5 do
    case rest do
      <<_::binary-size(^size), rest::binary>> -> lz4_frames(rest, acc, limit)
      _ -> truncated()
    end
  end

  def lz4_frames(<<@lz4_legacy_magic::32-little, _::binary>>, _acc, _limit),
    do: unsupported("legacy LZ4 frame format")

  def lz4_frames(<<@lz4_magic::32-little, _, _, _::binary>>, _acc, _limit),
    do: malformed("invalid LZ4 frame descriptor")

  def lz4_frames(data, _acc, _limit) when byte_size(data) < 8, do: truncated()
  def lz4_frames(_data, _acc, _limit), do: malformed("not an LZ4 frame (bad magic number)")

  defp lz4_content_size(<<>>), do: nil
  defp lz4_content_size(<<size::64-little>>), do: size

  # EndMark, then the optional content checksum.
  defp lz4_blocks(<<0::32, rest::binary>>, acc, _limit, frame) do
    content_size = byte_size(acc) - frame.start

    if frame.content_size not in [nil, content_size] do
      malformed("LZ4 frame content size mismatch")
    end

    if (frame.flg &&& 0x04) == 0 do
      {rest, acc}
    else
      lz4_content_checksum(rest, acc, frame.start, content_size)
    end
  end

  defp lz4_blocks(<<word::32-little, rest::binary>>, acc, limit, frame) do
    size = word &&& 0x7FFFFFFF
    sum_len = if (frame.flg &&& 0x10) == 0, do: 0, else: 4

    if size > frame.block_max, do: malformed("LZ4 block larger than the frame's block size")

    case rest do
      <<block::binary-size(^size), sum::binary-size(^sum_len), rest::binary>> ->
        if sum_len == 4 and sum != <<xxh32(block)::32-little>> do
          malformed("LZ4 block checksum mismatch")
        end

        lz4_blocks(rest, lz4_block(word >>> 31, block, acc, limit, frame), limit, frame)

      _ ->
        truncated()
    end
  end

  defp lz4_blocks(_data, _acc, _limit, _frame), do: truncated()

  defp lz4_content_checksum(<<sum::32-little, rest::binary>>, acc, start, size) do
    if sum != xxh32(binary_part(acc, start, size)) do
      malformed("LZ4 content checksum mismatch")
    end

    {rest, acc}
  end

  defp lz4_content_checksum(_data, _acc, _start, _size), do: truncated()

  # Stored block.
  defp lz4_block(1, block, acc, limit, _frame) do
    if byte_size(acc) + byte_size(block) > limit, do: too_long()
    <<acc::binary, block::binary>>
  end

  # Compressed block. Matches may reach back to the start of the frame when
  # blocks are linked, and only to the start of the block otherwise; a block
  # never decodes to more than the frame's block size.
  defp lz4_block(0, block, acc, limit, frame) do
    pos = byte_size(acc)
    floor = if (frame.flg &&& 0x20) == 0, do: frame.start, else: pos
    lz4_sequence(block, acc, floor, min(limit, pos + frame.block_max))
  end

  ## ---------------------------------------------------------------------
  ## LZ4 block format
  ## ---------------------------------------------------------------------

  # A sequence is a token (literal length, match length), the literals, and
  # a match (offset back into the output, length). The last sequence of a
  # block stops after its literals.
  defp lz4_sequence(<<15::4, ml::4, rest::binary>>, acc, floor, limit) do
    {lit_len, rest} = lz4_length(rest, 15)
    lz4_literals(rest, lit_len, ml, acc, floor, limit)
  end

  defp lz4_sequence(<<lit_len::4, ml::4, rest::binary>>, acc, floor, limit) do
    lz4_literals(rest, lit_len, ml, acc, floor, limit)
  end

  defp lz4_sequence(<<>>, _acc, _floor, _limit),
    do: malformed("LZ4 block ends without a final literal run")

  defp lz4_literals(data, lit_len, ml, acc, floor, limit) do
    if byte_size(acc) + lit_len > limit, do: too_long()

    case data do
      <<literals::binary-size(^lit_len)>> ->
        <<acc::binary, literals::binary>>

      <<literals::binary-size(^lit_len), offset::16-little, rest::binary>> ->
        lz4_match(rest, ml, offset, <<acc::binary, literals::binary>>, floor, limit)

      _ ->
        truncated()
    end
  end

  defp lz4_match(data, 15, offset, acc, floor, limit) do
    {match_len, rest} = lz4_length(data, 19)
    lz4_sequence(rest, lz4_copy(acc, offset, match_len, floor, limit), floor, limit)
  end

  defp lz4_match(data, ml, offset, acc, floor, limit) do
    lz4_sequence(data, lz4_copy(acc, offset, ml + 4, floor, limit), floor, limit)
  end

  defp lz4_length(<<255, rest::binary>>, len), do: lz4_length(rest, len + 255)
  defp lz4_length(<<byte, rest::binary>>, len), do: {len + byte, rest}
  defp lz4_length(<<>>, _len), do: truncated()

  # Copies `len` bytes starting `offset` bytes back from the end of `acc`.
  # When offset < len the match overlaps the bytes it produces, i.e. it
  # repeats the last `offset` bytes.
  defp lz4_copy(acc, offset, len, floor, limit) do
    size = byte_size(acc)

    cond do
      offset == 0 or size - offset < floor ->
        malformed("LZ4 match offset #{offset} reaches outside the decoded data")

      size + len > limit ->
        too_long()

      offset >= len ->
        <<acc::binary, binary_part(acc, size - offset, len)::binary>>

      true ->
        pattern = binary_part(acc, size - offset, offset)

        <<acc::binary, :binary.copy(pattern, div(len, offset))::binary,
          binary_part(pattern, 0, rem(len, offset))::binary>>
    end
  end

  ## ---------------------------------------------------------------------
  ## xxHash32 (LZ4 frame checksums)
  ## ---------------------------------------------------------------------

  @doc """
  xxHash32 of `data` with the given seed.
  """
  @spec xxh32(binary(), non_neg_integer()) :: non_neg_integer()
  def xxh32(data, seed \\ 0) when is_binary(data) do
    {h, tail} =
      if byte_size(data) >= 16 do
        xxh32_stripes(
          data,
          seed + @prime1 + @prime2 &&& @mask32,
          seed + @prime2 &&& @mask32,
          seed,
          seed - @prime1 &&& @mask32
        )
      else
        {seed + @prime5, data}
      end

    xxh32_tail(tail, h + byte_size(data) &&& @mask32)
  end

  defp xxh32_stripes(
         <<a::32-little, b::32-little, c::32-little, d::32-little, rest::binary>>,
         v1,
         v2,
         v3,
         v4
       ) do
    xxh32_stripes(
      rest,
      xxh32_round(v1, a),
      xxh32_round(v2, b),
      xxh32_round(v3, c),
      xxh32_round(v4, d)
    )
  end

  defp xxh32_stripes(tail, v1, v2, v3, v4) do
    {rotl32(v1, 1) + rotl32(v2, 7) + rotl32(v3, 12) + rotl32(v4, 18), tail}
  end

  defp xxh32_round(v, input), do: mul32(rotl32(v + mul32(input, @prime2), 13), @prime1)

  defp xxh32_tail(<<k::32-little, rest::binary>>, h),
    do: xxh32_tail(rest, mul32(rotl32(h + mul32(k, @prime3), 17), @prime4))

  defp xxh32_tail(<<byte, rest::binary>>, h),
    do: xxh32_tail(rest, mul32(rotl32(h + byte * @prime5, 11), @prime1))

  defp xxh32_tail(<<>>, h) do
    h = mul32(bxor(h, h >>> 15), @prime2)
    h = mul32(bxor(h, h >>> 13), @prime3)
    bxor(h, h >>> 16)
  end

  defp rotl32(x, r) do
    x = x &&& @mask32
    (x <<< r ||| x >>> (32 - r)) &&& @mask32
  end

  # 32-bit multiply in two 16-bit halves: intermediates stay below 2^49, so
  # a 64-bit VM never leaves small-integer arithmetic.
  defp mul32(x, prime) do
    (((x >>> 16) * prime &&& 0xFFFF) <<< 16) + (x &&& 0xFFFF) * prime &&& @mask32
  end

  ## ---------------------------------------------------------------------
  ## Errors
  ## ---------------------------------------------------------------------

  @spec truncated() :: no_return()
  defp truncated(), do: malformed("truncated LZ4 frame")

  @spec too_long() :: no_return()
  defp too_long(), do: malformed("compressed buffer holds more data than its declared length")

  @spec malformed(String.t()) :: no_return()
  defp malformed(message) do
    raise Arrow.DecodeError, kind: :malformed, message: "malformed: " <> message
  end

  @spec unsupported(String.t()) :: no_return()
  defp unsupported(message) do
    raise Arrow.DecodeError, kind: :unsupported, message: "unsupported: " <> message
  end
end
