# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.ArrayValuesTest do
  @moduledoc """
  The value-level API of `Arrow.Array`: `from_list/2`,
  `dictionary_from_list/3`, `to_list/2`, `at/3`, `slice/3`, `reduce/4`,
  `stream/2`, `copy/1` and `concat/1`.

  The round-trip tests are generated deterministically: every type gets
  value lists of several lengths (around the 8-slot bitmap byte boundary
  and the chunk size of `reduce/4`), with and without nulls.
  """

  use ExUnit.Case, async: true

  import Bitwise

  alias Arrow.{Array, Type}

  ## ---------------------------------------------------------------------
  ## Deterministic generators
  ## ---------------------------------------------------------------------

  # A small LCG, so the cases are the same on every run.
  defp rand(seed), do: rem(seed * 1_103_515_245 + 12_345, 2_147_483_648)

  defp in_range(seed, min, max),
    do: min + rem(rand(seed) * 2_147_483_648 + rand(seed + 1), max - min + 1)

  defp field(type, children, opts \\ []),
    do: Arrow.field("f", type, [children: children] ++ opts)

  # {label, type or field, fn seed -> non-nil value}
  defp leaf_cases do
    ints =
      for bits <- [8, 16, 32, 64], signed <- [true, false] do
        {min, max} =
          if signed,
            do: {-(1 <<< (bits - 1)), (1 <<< (bits - 1)) - 1},
            else: {0, (1 <<< bits) - 1}

        {"int#{bits} signed=#{signed}", Type.int(bits, signed),
         fn seed -> Enum.at([min, max, 0, in_range(seed, min, max)], rem(seed, 4)) end}
      end

    ints ++
      [
        {"bool", Type.bool(), fn seed -> rem(rand(seed), 3) == 0 end},
        {"float64", Type.float64(),
         fn seed ->
           Enum.at(
             [:nan, :infinity, :neg_infinity, 0.0, -1.5e300, 5.0e-324, rand(seed) / 7],
             rem(seed, 7)
           )
         end},
        {"float32", Type.float32(),
         fn seed ->
           # Only values a float32 holds exactly read back unchanged.
           Enum.at(
             [:nan, :infinity, :neg_infinity, 0.5, -3.0, rem(rand(seed), 4096) / 8],
             rem(seed, 6)
           )
         end},
        {"utf8", Type.utf8(), &string/1},
        {"large_utf8", Type.large_utf8(), &string/1},
        {"binary", Type.binary(), &bytes/1},
        {"large_binary", Type.large_binary(), &bytes/1},
        {"fixed_size_binary", Type.fixed_size_binary(3), fn seed -> <<rand(seed)::24>> end},
        {"date32", Type.date32(), &in_range(&1, -100_000, 100_000)},
        {"date64", Type.date64(), &(in_range(&1, -100_000, 100_000) * 86_400_000)},
        {"time32 s", Type.time32(:second), &in_range(&1, 0, 86_399)},
        {"time64 ns", Type.time64(:nanosecond), &in_range(&1, 0, 86_399_999_999_999)},
        {"timestamp us UTC", Type.timestamp(:microsecond, "UTC"),
         &in_range(&1, -(1 <<< 62), 1 <<< 62)},
        {"timestamp s naive", Type.timestamp(:second), &in_range(&1, -(1 <<< 40), 1 <<< 40)},
        {"duration ms", Type.duration(:millisecond), &in_range(&1, -(1 <<< 62), 1 <<< 62)},
        {"decimal32", Type.decimal(32, 9, 2), &in_range(&1, -999_999_999, 999_999_999)},
        {"decimal64", Type.decimal(64, 18, 0), &in_range(&1, -(10 ** 18) + 1, 10 ** 18 - 1)},
        {"decimal128", Type.decimal(128, 38, 10), &in_range(&1, -(10 ** 38) + 1, 10 ** 38 - 1)},
        {"decimal256", Type.decimal(256, 76, 10), &in_range(&1, -(10 ** 76) + 1, 10 ** 76 - 1)},
        {"interval year_month", Type.interval(:year_month), &in_range(&1, -1200, 1200)},
        {"interval day_time", Type.interval(:day_time),
         fn seed ->
           %{days: in_range(seed, -1000, 1000), milliseconds: in_range(seed + 5, -5000, 5000)}
         end},
        {"interval month_day_nano", Type.interval(:month_day_nano),
         fn seed ->
           %{
             months: in_range(seed, -100, 100),
             days: in_range(seed + 3, -100, 100),
             nanoseconds: in_range(seed + 7, -(1 <<< 62), 1 <<< 62)
           }
         end}
      ]
  end

  defp string(seed),
    do: Enum.at(["", "a", "héllo", "日本語", String.duplicate("x", 70)], rem(seed, 5))

  defp bytes(seed),
    do: Enum.at([<<>>, <<0>>, <<255, 0, 128>>, :binary.copy(<<7>>, 100)], rem(seed, 4))

  defp nested_cases do
    int = Arrow.field("item", Type.int32())
    str = Arrow.field("item", Type.utf8())
    small_list = fn seed, gen -> for i <- 0..rem(seed, 4)//1, i > 0, do: gen.(seed + i) end
    int_or_nil = fn seed -> if rem(seed, 5) == 0, do: nil, else: in_range(seed, -1000, 1000) end
    str_or_nil = fn seed -> if rem(seed, 4) == 0, do: nil, else: string(seed) end

    inner_list = Arrow.field("item", Type.list(), children: [int])

    struct_fields = [
      Arrow.field("a", Type.int32()),
      Arrow.field("b", Type.utf8()),
      Arrow.field("c", Type.list(), children: [int])
    ]

    entries =
      Arrow.field("entries", Type.struct(),
        nullable: false,
        children: [
          Arrow.field("key", Type.utf8(), nullable: false),
          Arrow.field("value", Type.int32())
        ]
      )

    [
      {"list<int32>", field(Type.list(), [int]), &small_list.(&1, int_or_nil)},
      {"large_list<utf8>", field(Type.large_list(), [str]), &small_list.(&1, str_or_nil)},
      {"list<list<int32>>", field(Type.list(), [inner_list]),
       fn seed -> small_list.(seed, fn s -> small_list.(s, int_or_nil) end) end},
      {"fixed_size_list<int32, 3>", field(Type.fixed_size_list(3), [int]),
       fn seed -> for i <- 1..3, do: int_or_nil.(seed + i) end},
      {"struct<int32, utf8, list<int32>>", field(Type.struct(), struct_fields),
       fn seed ->
         [int_or_nil.(seed), str_or_nil.(seed + 1), small_list.(seed + 2, int_or_nil)]
       end},
      {"struct<>", field(Type.struct(), []), fn _seed -> [] end},
      {"map<utf8, int32>", field(Type.map(), [entries]),
       fn seed -> small_list.(seed, fn s -> {"k#{s}", int_or_nil.(s)} end) end},
      {"list<struct<int32, utf8>>",
       field(Type.list(), [
         Arrow.field("item", Type.struct(), children: Enum.take(struct_fields, 2))
       ]),
       fn seed ->
         small_list.(seed, fn s ->
           if rem(s, 3) == 0, do: nil, else: [int_or_nil.(s), str_or_nil.(s)]
         end)
       end}
    ]
  end

  defp cases, do: leaf_cases() ++ nested_cases()

  # Value lists for one case: several lengths, without nulls and with
  # nulls in a seed-dependent pattern.
  defp value_lists(gen) do
    for n <- [0, 1, 7, 8, 9, 64, 1030], nulls? <- [false, true], n > 0 or not nulls? do
      for i <- 0..(n - 1)//1 do
        if nulls? and rem(rand(i + n), 3) == 0, do: nil, else: gen.(i * 31 + n)
      end
    end
  end

  ## ---------------------------------------------------------------------
  ## from_list / to_list
  ## ---------------------------------------------------------------------

  describe "from_list/2 and to_list/2" do
    test "to_list(from_list(type, values)) == values for every type" do
      for {label, type, gen} <- cases(), values <- value_lists(gen) do
        array = Array.from_list(type, values)
        nulls = Enum.count(values, &is_nil/1)

        assert Array.to_list(array) == values, label
        assert Array.length(array) == length(values), label
        assert Array.null_count(array) == nulls, label
        assert is_nil(array.validity) == (nulls == 0), label
      end
    end

    test "arrays are the documented maps" do
      assert Array.from_list(Type.int16(), [1, nil, -2]) == %{
               type: Type.int16(),
               length: 3,
               null_count: 1,
               validity: <<0b101>>,
               values: <<1, 0, 0, 0, 254, 255>>
             }

      assert Array.from_list(Type.utf8(), ["ab", nil, "c"]) == %{
               type: Type.utf8(),
               length: 3,
               null_count: 1,
               validity: <<0b101>>,
               offsets: <<0::32, 2::little-32, 2::little-32, 3::little-32>>,
               values: "abc"
             }

      assert Array.from_list(Type.null(), [nil, nil]) == Array.null(2)

      assert Array.from_list(Type.bool(), [true, false, true]) ==
               Array.new(Type.bool(), length: 3, values: <<0b101>>)
    end

    test "a nested array is described by its field, and matches a hand-built one" do
      list = field(Type.list(), [Arrow.field("item", Type.int32())])

      assert Array.from_list(list, [[1, 2], nil, [], [3]]) == %{
               type: Type.list(),
               length: 4,
               null_count: 1,
               validity: <<0b1101>>,
               offsets: <<0::32, 2::little-32, 2::little-32, 2::little-32, 3::little-32>>,
               values: Array.from_list(Type.int32(), [1, 2, 3])
             }

      assert_raise ArgumentError, ~r/field with exactly one child/, fn ->
        Array.from_list(Type.list(), [[1]])
      end
    end

    test "non-finite floats are written with the canonical bit patterns" do
      assert Array.from_list(Type.float64(), [:nan, :infinity, :neg_infinity]).values ==
               <<0x7FF8000000000000::little-64, 0x7FF0000000000000::little-64,
                 0xFFF0000000000000::little-64>>

      assert Array.from_list(Type.float32(), [:nan, :infinity, :neg_infinity]).values ==
               <<0x7FC00000::little-32, 0x7F800000::little-32, 0xFF800000::little-32>>
    end

    test "every NaN payload, of either sign, reads as :nan" do
      bits64 = [0x7FF8000000000000, 0x7FF0000000000001, 0xFFF8000000000000, 0xFFFFFFFFFFFFFFFF]

      a =
        Array.new(Type.float64(),
          length: 4,
          values: for(b <- bits64, into: <<>>, do: <<b::little-64>>)
        )

      assert Array.to_list(a) == [:nan, :nan, :nan, :nan]

      bits32 = [0x7FC00000, 0x7F800001, 0xFFC00000]

      a =
        Array.new(Type.float32(),
          length: 3,
          values: for(b <- bits32, into: <<>>, do: <<b::little-32>>)
        )

      assert Array.to_list(a) == [:nan, :nan, :nan]
      assert Array.at(a, 1) == :nan
    end

    test "float columns take integers the width holds exactly" do
      assert Array.to_list(Array.from_list(Type.float64(), [1, 2.5])) == [1.0, 2.5]

      assert_raise ArgumentError, ~r/slot 1: 9007199254740993 /, fn ->
        Array.from_list(Type.float64(), [1.0, 9_007_199_254_740_993])
      end

      assert_raise ArgumentError, ~r/slot 0: 1.0e300 is not a valid :float32/, fn ->
        Array.from_list(Type.float32(), [1.0e300])
      end
    end

    test "out-of-range and wrong-typed values raise, naming the slot" do
      bad = [
        {Type.int8(), [1, 2, 128], "slot 2: 128"},
        {Type.int8(), [-129], "slot 0: -129"},
        {Type.uint8(), [0, -1], "slot 1: -1"},
        {Type.uint64(), [1 <<< 64], "slot 0: 18446744073709551616"},
        {Type.int64(), [0, 1 <<< 63], "slot 1: 9223372036854775808"},
        {Type.int32(), [1, "2"], ~s(slot 1: "2")},
        {Type.int32(), [1.0], "slot 0: 1.0"},
        {Type.float64(), [1.0, "x"], ~s(slot 1: "x")},
        {Type.float64(), [:inf], "slot 0: :inf"},
        {Type.bool(), [true, false, 1], "slot 2: 1"},
        {Type.bool(), List.duplicate(true, 9) ++ [:yes], "slot 9: :yes"},
        {Type.utf8(), ["a", :b], "slot 1: :b"},
        {Type.utf8(), ["ok", <<255>>], "slot 1: <<255>> is not valid UTF-8"},
        {Type.binary(), [1], "slot 0: 1"},
        {Type.fixed_size_binary(2), ["ab", "abc"], ~s(slot 1: "abc")},
        {Type.date32(), [0, 1 <<< 31], "slot 1: 2147483648"},
        {Type.decimal(128, 3, 0), [999, 1000], "slot 1: 1000 has more than 3 digits"},
        {Type.decimal(32, 9, 0), [:x], "slot 0: :x"},
        {Type.interval(:day_time), [%{days: 1}], "slot 0: %{days: 1}"},
        {Type.interval(:month_day_nano), [nil, 3], "slot 1: 3"},
        {Type.null(), [nil, 1], "slot 1: 1"},
        {field(Type.list(), [Arrow.field("item", Type.int8())]), [[1], 2], "slot 1: 2"},
        {field(Type.fixed_size_list(2), [Arrow.field("item", Type.int8())]), [[1, 2], [1]],
         "slot 1: [1]"},
        {field(Type.struct(), [Arrow.field("a", Type.int8())]), [[1], [1, 2]], "slot 1: [1, 2]"}
      ]

      for {type, values, message} <- bad do
        error = assert_raise ArgumentError, fn -> Array.from_list(type, values) end
        assert error.message =~ message, "#{inspect(type)}: #{error.message}"
      end
    end

    test "an error in a nested value names the child field and its slot" do
      list = field(Type.list(), [Arrow.field("item", Type.int8())])

      assert_raise ArgumentError,
                   ~s(in child field "item": slot 2: 300 is not a valid :int8 value),
                   fn ->
                     Array.from_list(list, [[1, 2], [300]])
                   end
    end

    test "nullable: false is enforced, except under a null parent" do
      assert_raise ArgumentError, ~r/slot 1: nil in a field with nullable: false/, fn ->
        Array.from_list(field(Type.int32(), [], nullable: false), [1, nil])
      end

      strict = Arrow.field("item", Type.int32(), nullable: false)

      assert_raise ArgumentError, ~r/child field "item" has nullable: false/, fn ->
        Array.from_list(field(Type.list(), [strict]), [[1, nil]])
      end

      assert_raise ArgumentError, ~r/child field "item" has nullable: false/, fn ->
        Array.from_list(field(Type.struct(), [strict]), [[1], [nil], nil])
      end

      # A null struct or fixed-size-list slot still needs child slots.
      assert Array.to_list(Array.from_list(field(Type.struct(), [strict]), [[1], nil])) == [
               [1],
               nil
             ]

      assert Array.to_list(
               Array.from_list(field(Type.fixed_size_list(2), [strict]), [nil, [1, 2]])
             ) ==
               [nil, [1, 2]]
    end

    test "32-bit offsets that would overflow are rejected" do
      assert_raise ArgumentError, ~r/do not fit 32 bits/, fn ->
        Arrow.Buffer.pack_int32_offsets([0x7FFFFFFF, 1])
      end
    end

    test "a dictionary-encoded field is pointed at dictionary_from_list/3" do
      f = Arrow.field("d", Type.utf8(), dictionary: Arrow.dictionary_encoding(0, Type.int8()))
      assert_raise ArgumentError, ~r/dictionary_from_list/, fn -> Array.from_list(f, ["a"]) end
    end
  end

  describe "from_list/2 with calendar structs" do
    test "Date" do
      dates = [~D[1970-01-01], ~D[1970-01-02], ~D[1969-12-31], ~D[2024-02-29], nil]
      assert Array.to_list(Array.from_list(Type.date32(), dates)) == [0, 1, -1, 19_782, nil]

      assert Array.to_list(Array.from_list(Type.date64(), dates)) ==
               [0, 86_400_000, -86_400_000, 19_782 * 86_400_000, nil]
    end

    test "Time, in the unit of the type" do
      t = ~T[01:02:03.004005]
      micros = (3600 + 120 + 3) * 1_000_000 + 4005
      assert Array.to_list(Array.from_list(Type.time64(:microsecond), [t])) == [micros]
      assert Array.to_list(Array.from_list(Type.time64(:nanosecond), [t])) == [micros * 1000]
      assert Array.to_list(Array.from_list(Type.time32(:second), [~T[01:02:03]])) == [3723]

      assert Array.to_list(Array.from_list(Type.time32(:millisecond), [~T[00:00:01.500]])) == [
               1500
             ]
    end

    test "precision the unit cannot hold is rejected, not truncated" do
      assert_raise ArgumentError, ~r/slot 1: ~T\[00:00:01.500\] has more precision/, fn ->
        Array.from_list(Type.time32(:second), [~T[00:00:01], ~T[00:00:01.500]])
      end

      assert_raise ArgumentError, ~r/slot 0: .* has more precision/, fn ->
        Array.from_list(Type.timestamp(:millisecond, "UTC"), [~U[2024-01-01 00:00:00.000001Z]])
      end
    end

    test "DateTime in a zoned column stores the UTC instant" do
      utc = ~U[2024-03-10 12:00:00Z]
      # The same instant written with a +02:00 offset.
      plus_two = %{utc | hour: 14, utc_offset: 7200, time_zone: "Etc/GMT-2", zone_abbr: "+02"}
      assert DateTime.compare(utc, plus_two) == :eq
      unix = DateTime.to_unix(utc)

      for tz <- ["UTC", "Europe/Stockholm"] do
        assert Array.to_list(
                 Array.from_list(Type.timestamp(:second, tz), [utc, plus_two, nil, 5])
               ) ==
                 [unix, unix, nil, 5]
      end

      assert Array.to_list(Array.from_list(Type.timestamp(:nanosecond, "UTC"), [utc])) ==
               [unix * 1_000_000_000]

      assert Array.to_list(
               Array.from_list(Type.timestamp(:millisecond, "UTC"), [~U[1969-12-31 23:59:59.500Z]])
             ) ==
               [-500]
    end

    test "NaiveDateTime in a naive column stores the wall clock" do
      assert Array.to_list(
               Array.from_list(Type.timestamp(:second), [
                 ~N[1970-01-01 00:01:00],
                 ~N[1969-12-31 23:59:59]
               ])
             ) ==
               [60, -1]

      assert Array.to_list(
               Array.from_list(Type.timestamp(:microsecond), [~N[1970-01-01 00:00:00.000007]])
             ) ==
               [7]
    end

    test "naive and zoned are not mixed, and structs only go where they belong" do
      for {type, value} <- [
            {Type.timestamp(:second), ~U[2024-01-01 00:00:00Z]},
            {Type.timestamp(:second, "UTC"), ~N[2024-01-01 00:00:00]},
            {Type.date32(), ~N[2024-01-01 00:00:00]},
            {Type.time32(:second), ~D[2024-01-01]},
            {Type.timestamp(:second), ~D[2024-01-01]}
          ] do
        assert_raise ArgumentError, ~r/slot 1: .* cannot be stored in a column of type/, fn ->
          Array.from_list(type, [0, value])
        end
      end

      assert_raise ArgumentError, ~r/slot 0: ~D\[2024-01-01\]/, fn ->
        Array.from_list(Type.duration(:second), [~D[2024-01-01]])
      end
    end
  end

  describe "dictionary_from_list/3" do
    test "indices in order of first appearance, nil as a null index" do
      {indices, dictionary} =
        Array.dictionary_from_list(Type.utf8(), ["b", "a", nil, "b", "c", "a"])

      assert indices == Array.from_list(Type.int32(), [0, 1, nil, 0, 2, 1])
      assert dictionary == Array.from_list(Type.utf8(), ["b", "a", "c"])

      column = Array.dictionary(3, indices)
      assert Array.to_list(column, %{3 => dictionary}) == ["b", "a", nil, "b", "c", "a"]
    end

    test "round-trips for every leaf type" do
      for {label, type, gen} <- leaf_cases() do
        values = for i <- 0..40, do: if(rem(i, 6) == 0, do: nil, else: gen.(rem(i, 9)))
        {indices, dictionary} = Array.dictionary_from_list(type, values, index_type: Type.uint8())
        assert indices.type == Type.uint8(), label
        assert Array.to_list(Array.dictionary(0, indices), %{0 => dictionary}) == values, label
        assert Array.null_count(dictionary) == 0, label
      end
    end

    test "an index type too small for the dictionary raises" do
      assert_raise ArgumentError, ~r/slot 128: 128 is not a valid :int8 value/, fn ->
        Array.dictionary_from_list(Type.int32(), Enum.to_list(0..128), index_type: Type.int8())
      end

      assert_raise ArgumentError, ~r/:index_type must be an :int type/, fn ->
        Array.dictionary_from_list(Type.int32(), [1], index_type: Type.utf8())
      end
    end
  end

  ## ---------------------------------------------------------------------
  ## at / slice / reduce / stream / copy
  ## ---------------------------------------------------------------------

  describe "at/3" do
    test "is to_list at that index, for every type" do
      for {label, type, gen} <- cases() do
        values = for i <- 0..40, do: if(rem(i, 5) == 2, do: nil, else: gen.(i * 17))
        array = Array.from_list(type, values)

        for {expected, i} <- Enum.with_index(values) do
          assert Array.at(array, i) == expected, "#{label} at #{i}"
        end
      end
    end

    test "null arrays and out-of-range indices" do
      assert Array.at(Array.null(2), 1) == nil
      array = Array.from_list(Type.int32(), [1, 2])

      for index <- [-1, 2, 1.0, nil] do
        assert_raise ArgumentError, ~r/out of range for an array of length 2/, fn ->
          Array.at(array, index)
        end
      end

      assert_raise ArgumentError, fn -> Array.at(Array.null(2), 2) end
    end

    test "resolves dictionary-encoded columns through the registry" do
      {indices, dictionary} = Array.dictionary_from_list(Type.utf8(), ["x", nil, "y", "x"])
      column = Array.dictionary(9, indices)
      dicts = %{9 => dictionary}

      assert for(i <- 0..3, do: Array.at(column, i, dicts)) == ["x", nil, "y", "x"]

      assert_raise ArgumentError, "no dictionary registered for id 9", fn ->
        Array.at(column, 0)
      end

      bad = Array.dictionary(9, Array.from_list(Type.int32(), [2]))

      assert_raise ArgumentError,
                   "dictionary index 2 out of bounds for dictionary id 9 of length 2",
                   fn -> Array.at(bad, 0, dicts) end
    end

    test "does not look at the rest of the column" do
      # Only slot 1's bytes exist; reading any other slot would raise.
      array = Array.new(Type.int32(), length: 1_000_000, values: <<0::32, 77::little-32>>)
      assert Array.at(array, 1) == 77
    end
  end

  describe "slice/3" do
    test "is Enum.slice of the values at every offset, for every type" do
      for {label, type, gen} <- cases() do
        values = for i <- 0..20, do: if(rem(i, 4) == 1, do: nil, else: gen.(i * 13))
        array = Array.from_list(type, values)

        for offset <- [0, 1, 3, 8, 9, 16, 21],
            count <- [0, 1, 5, 8, 13, 21],
            offset + count <= 21 do
          slice = Array.slice(array, offset, count)
          expected = Enum.slice(values, offset, count)
          where = "#{label} slice(#{offset}, #{count})"

          assert Array.to_list(slice) == expected, where
          assert Array.length(slice) == count, where
          assert Array.null_count(slice) == Enum.count(expected, &is_nil/1), where
          # A slice is an ordinary array: it can be sliced, copied and read again.
          assert Array.to_list(Array.copy(slice)) == expected, where

          assert Array.to_list(Array.slice(slice, div(count, 2), count - div(count, 2))) ==
                   Enum.drop(expected, div(count, 2)),
                 where
        end
      end
    end

    # A slice whose values and child arrays are cut off at its last
    # offset, at every depth.
    defp trimmed(%{type: %{name: name}, offsets: offsets, values: values, length: n} = a) do
      bits = if name in [:large_utf8, :large_binary, :large_list], do: 64, else: 32
      skip = n * div(bits, 8)
      <<_::binary-size(^skip), last::little-size(^bits), _::binary>> = offsets

      if is_binary(values),
        do: %{a | values: binary_part(values, 0, last)},
        else: %{a | values: trimmed(Array.slice(values, 0, last))}
    end

    defp trimmed(%{values: %{} = child} = a), do: %{a | values: trimmed(child)}
    defp trimmed(%{children: children} = a), do: %{a | children: Enum.map(children, &trimmed/1)}
    defp trimmed(a), do: a

    test "prefixes/2 is slice(array, 0, n) for every n, cut off at its last offset" do
      lengths = [0, 0, 1, 5, 8, 8, 9, 13, 16, 17, 21, 21]

      for {label, type, gen} <- cases(),
          nulls <- [true, false] do
        values =
          for i <- 0..20, do: if(nulls and rem(i, 4) == 1, do: nil, else: gen.(i * 13))

        array = Array.from_list(type, values)
        # A source that is itself a slice: offsets and child arrays that
        # do not start at zero, and a re-packed bitmap.
        slice = Array.slice(Array.concat([array, array]), 3, 21)

        for source <- [array, slice] do
          prefixes = Array.prefixes(source, lengths)
          slices = Enum.map(lengths, &Array.slice(source, 0, &1))

          assert Enum.drop(prefixes, -2) == slices |> Enum.drop(-2) |> Enum.map(&trimmed/1), label
          # The whole array is the array.
          assert Enum.take(prefixes, -2) == [source, source], label
          assert Enum.map(prefixes, &Array.to_list/1) == Enum.map(slices, &Array.to_list/1), label

          for prefix <- prefixes do
            assert Arrow.validate(prefix, level: :full) == :ok, label
          end
        end

        assert Array.prefixes(array, []) == []
      end

      # Nulls only at the far end: the prefixes before them have no bitmap.
      late = Array.from_list(Type.int32(), Enum.to_list(1..19) ++ [nil, 21])

      assert [%{validity: nil, null_count: 0}, %{validity: <<_, _, _>>, null_count: 1}, ^late] =
               Array.prefixes(late, [19, 20, 21])

      {indices, dictionary} = Array.dictionary_from_list(Type.utf8(), ["a", "b", nil, "a"])
      column = Array.dictionary(1, indices)

      assert Array.prefixes(column, [1, 3, 4]) == Enum.map([1, 3, 4], &Array.slice(column, 0, &1))

      assert column |> Array.prefixes([3]) |> hd() |> Array.to_list(%{1 => dictionary}) ==
               ["a", "b", nil]

      assert Array.prefixes(Array.null(4), [0, 2, 4]) ==
               [Array.null(0), Array.null(2), Array.null(4)]

      # A prefix has nothing of the slots after it: no child slots, no
      # bytes.
      item = Arrow.field("item", Type.utf8())
      lists = Arrow.field("l", Type.list(), children: [item])
      array = Array.from_list(lists, [["a", "bc"], ["d"], ["e", "f", "g"]])

      assert [%{values: %{length: 0, values: ""}}, %{values: %{length: 3, values: "abcd"}}] =
               Array.prefixes(array, [0, 2])

      assert %{values: %{length: 6, values: "abcdefg"}} = Array.slice(array, 0, 2)

      # Offsets that lead nowhere (the :basic level checks the first and
      # the last) cut nothing off.
      strings =
        Array.new(Type.utf8(),
          length: 3,
          offsets: <<0::little-32, 100::little-32, -5::little-signed-32, 3::little-32>>,
          values: "xyz"
        )

      assert Array.prefixes(strings, [1, 2, 3]) ==
               Enum.map([1, 2, 3], &Array.slice(strings, 0, &1))
    end

    test "prefixes/2 counts every validity bit once, however many prefixes there are" do
      # 4,000 prefixes of 400,000 slots with nulls. Slicing each of them
      # counts 800 million bits in all, some 100 million reductions.
      values = :binary.copy(<<0::32>>, 400_000)
      validity = :binary.copy(<<0b11110111>>, 50_000)

      array =
        Array.new(Type.int32(),
          length: 400_000,
          null_count: 50_000,
          validity: validity,
          values: values
        )

      lengths = Enum.map(1..4000, &(&1 * 100))

      {:reductions, before} = Process.info(self(), :reductions)
      prefixes = Array.prefixes(array, lengths)
      {:reductions, after_} = Process.info(self(), :reductions)

      assert after_ - before < 2_000_000
      assert List.last(prefixes) == array
      assert Enum.at(prefixes, 1233) == Array.slice(array, 0, 123_400)
    end

    test "value buffers are shared, bitmaps re-packed only off a byte boundary" do
      array = Array.from_list(Type.int32(), [1, nil, 3, 4, 5, 6, 7, 8, nil, 10, 11, 12])

      assert Array.slice(array, 2, 3) == %{
               type: Type.int32(),
               length: 3,
               null_count: 0,
               validity: nil,
               values: binary_part(array.values, 8, 12)
             }

      assert %{validity: <<0b01>>, null_count: 1, length: 2} = Array.slice(array, 7, 2)
      assert %{validity: <<0b101>>, null_count: 1, length: 3} = Array.slice(array, 7, 3)
      # Byte-aligned: the bitmap is the tail of the original.
      assert %{validity: <<0b1110>>, null_count: 1, length: 4} = Array.slice(array, 8, 4)

      strings = Array.from_list(Type.utf8(), ["a", "bb", "ccc"])
      slice = Array.slice(strings, 1, 2)
      assert slice.values == strings.values
      assert slice.offsets == <<1::little-32, 3::little-32, 6::little-32>>
    end

    test "dictionary columns slice their indices" do
      {indices, dictionary} = Array.dictionary_from_list(Type.utf8(), ["a", "b", nil, "a"])
      slice = Array.slice(Array.dictionary(1, indices), 1, 3)
      assert %{dictionary_id: 1, indices: %{length: 3}} = slice
      assert Array.to_list(slice, %{1 => dictionary}) == ["b", nil, "a"]
    end

    test "out-of-range slices raise" do
      array = Array.from_list(Type.int32(), [1, 2, 3])

      for {offset, count} <- [{0, 4}, {3, 1}, {-1, 1}, {1, -1}, {4, 0}, {0, 1.0}] do
        assert_raise ArgumentError, ~r/out of range for an array of length 3/, fn ->
          Array.slice(array, offset, count)
        end
      end

      assert Array.to_list(Array.slice(array, 3, 0)) == []
    end

    test "a slice survives the IPC stream format" do
      list = Arrow.field("l", Type.list(), children: [Arrow.field("item", Type.utf8())])
      values = [["a"], nil, ["b", nil, "c"], [], ["d"], ["e", "f"], nil, ["g"], ["h"], ["i"]]
      slice = Array.slice(Array.from_list(list, values), 2, 7)

      schema = Arrow.schema([list])
      batch = Arrow.record_batch(schema, [slice])
      {:ok, decoded} = Arrow.Ipc.Stream.decode(Arrow.Ipc.Stream.encode(schema, [batch]))
      assert Array.to_list(hd(hd(decoded.batches).columns)) == Enum.slice(values, 2, 7)
    end
  end

  describe "reduce/4 and stream/2" do
    test "visit the values of to_list, in order, for every type" do
      for {label, type, gen} <- cases(), n <- [0, 5, 1024, 2500] do
        values = for i <- 0..(n - 1)//1, do: if(rem(i, 7) == 3, do: nil, else: gen.(i))
        array = Array.from_list(type, values)

        assert Array.reduce(array, [], &[&1 | &2]) == Enum.reverse(values), label
        assert Enum.to_list(Array.stream(array)) == values, label
      end
    end

    test "resolve dictionaries, also inside nested columns" do
      {indices, dictionary} =
        Array.dictionary_from_list(Type.utf8(), for(i <- 0..2999, do: "v#{rem(i, 50)}"))

      column = Array.dictionary(4, indices)
      dicts = %{4 => dictionary}
      expected = Array.to_list(column, dicts)

      assert Array.reduce(column, [], &[&1 | &2], dicts) == Enum.reverse(expected)
      assert Enum.to_list(Array.stream(column, dicts)) == expected

      list =
        Array.new(Type.list(),
          length: 1500,
          offsets: Arrow.Buffer.pack_int32_offsets(List.duplicate(2, 1500)),
          values: column
        )

      assert Array.reduce(list, [], &[&1 | &2], dicts) ==
               expected |> Enum.chunk_every(2) |> Enum.reverse()

      assert Enum.take(Array.stream(list, dicts), 2) == [["v0", "v1"], ["v2", "v3"]]

      assert_raise ArgumentError, "no dictionary registered for id 4", fn ->
        Array.reduce(column, 0, fn _, acc -> acc end)
      end
    end

    test "the stream is lazy: only the chunks consumed are converted" do
      # The values buffer covers the first chunk only; touching the second
      # would raise.
      array =
        Array.new(Type.int32(), length: 1_000_000, values: :binary.copy(<<1::little-32>>, 1024))

      assert array |> Array.stream() |> Enum.take(1024) |> Enum.sum() == 1024
      assert_raise ArgumentError, fn -> array |> Array.stream() |> Enum.take(1025) end
    end

    test "folding a large column uses a fraction of the memory of its list" do
      n = 400_000
      array = Array.new(Type.int64(), length: n, values: :binary.copy(<<1::little-64>>, n))

      heap_words = fn fun ->
        task =
          Task.async(fn ->
            result = fun.()
            {result, Process.info(self(), :total_heap_size) |> elem(1)}
          end)

        Task.await(task, 30_000)
      end

      {sum, folded} = heap_words.(fn -> Array.reduce(array, 0, &(&1 + &2)) end)
      {_, listed} = heap_words.(fn -> array |> Array.to_list() |> length() end)

      assert sum == n
      # The list is 2 words a slot; a fold holds one 1024-slot chunk.
      assert listed > n
      assert folded < div(n, 10)
    end
  end

  describe "copy/1" do
    test "keeps the values and detaches every buffer, for every type" do
      for {label, type, gen} <- cases() do
        values = for i <- 0..99, do: if(rem(i, 6) == 0, do: nil, else: gen.(i * 3))
        array = Array.from_list(type, values)
        copy = Array.copy(array)

        assert Array.to_list(copy) == values, label
        assert copy == array, label
      end
    end

    test "a copy does not reference the binary the array was cut from" do
      big = :binary.copy(<<5::little-64>>, 100_000)
      array = Array.new(Type.int64(), length: 10, values: binary_part(big, 8000, 80))

      assert :binary.referenced_byte_size(array.values) == byte_size(big)
      copy = Array.copy(array)
      assert :binary.referenced_byte_size(copy.values) == 80
      assert Array.to_list(copy) == List.duplicate(5, 10)
    end

    test "a decoded column no longer keeps the IPC stream alive" do
      schema = Arrow.schema([Arrow.field("a", Type.int64()), Arrow.field("b", Type.utf8())])
      a = Array.from_list(Type.int64(), Enum.to_list(1..50_000))

      b =
        Array.from_list(
          Type.utf8(),
          for(i <- 1..50_000, do: if(rem(i, 9) == 0, do: nil, else: "row #{i}"))
        )

      stream = Arrow.Ipc.Stream.encode(schema, [Arrow.record_batch(schema, [a, b])])
      {:ok, %{batches: [%{columns: [decoded_a, decoded_b]}]}} = Arrow.Ipc.Stream.decode(stream)

      assert :binary.referenced_byte_size(decoded_a.values) > 2 * byte_size(decoded_a.values)

      for {decoded, original} <- [{decoded_a, a}, {decoded_b, b}] do
        copy = Array.copy(decoded)
        assert copy == original

        for key <- [:validity, :offsets, :values], is_binary(copy[key]) do
          assert :binary.referenced_byte_size(copy[key]) == byte_size(copy[key])
        end
      end
    end

    test "compacts a slice: only the referenced values are kept, offsets rebased" do
      list = field(Type.list(), [Arrow.field("item", Type.utf8())])
      values = for i <- 0..99, do: if(rem(i, 10) == 0, do: nil, else: ["a#{i}", "b#{i}"])
      slice = Array.slice(Array.from_list(list, values), 37, 5)
      copy = Array.copy(slice)

      assert Array.to_list(copy) == Enum.slice(values, 37, 5)
      assert copy == Array.from_list(list, Enum.slice(values, 37, 5))
      assert copy.values.length == 8
      assert byte_size(copy.values.values) < 40
    end

    test "null and dictionary arrays" do
      assert Array.copy(Array.null(3)) == Array.null(3)
      {indices, _} = Array.dictionary_from_list(Type.utf8(), ["a", "b"])
      assert Array.copy(Array.dictionary(2, indices)) == Array.dictionary(2, indices)
    end
  end

  describe "Arrow.Type helpers behind the value API" do
    test "byte_width/1 is the slot size of every fixed-width type" do
      for {type, width} <- [
            {Type.int8(), 1},
            {Type.uint16(), 2},
            {Type.int32(), 4},
            {Type.uint64(), 8},
            {Type.float32(), 4},
            {Type.float64(), 8},
            {Type.date32(), 4},
            {Type.date64(), 8},
            {Type.time32(:second), 4},
            {Type.time64(:nanosecond), 8},
            {Type.timestamp(:second, "UTC"), 8},
            {Type.duration(:second), 8},
            {Type.interval(:year_month), 4},
            {Type.interval(:day_time), 8},
            {Type.interval(:month_day_nano), 16},
            {Type.decimal(32, 9, 0), 4},
            {Type.decimal(256, 76, 0), 32},
            {Type.fixed_size_binary(5), 5}
          ] do
        assert Type.byte_width(type) == width
        assert Type.layout(type) == :fixed_width
        # One slot of that width is exactly what from_list writes.
        assert byte_size(Array.from_list(type, [nil]).values) == width
      end
    end

    test "primitive_kind/1 covers decimals" do
      assert Type.primitive_kind(Type.decimal(32, 9, 0)) == :int32
      assert Type.primitive_kind(Type.decimal(64, 18, 0)) == :int64
      assert Type.primitive_kind(Type.decimal(128, 38, 0)) == :int128
      assert Type.primitive_kind(Type.decimal(256, 76, 0)) == :int256
    end
  end

  ## ---------------------------------------------------------------------
  ## to_list on foreign / large input
  ## ---------------------------------------------------------------------

  describe "to_list/2 hardening" do
    test "fixed_size_binary is bounded by length, not by the buffer" do
      array = Array.new(Type.fixed_size_binary(2), length: 2, values: <<"aabb", 0, 0, 0, 0>>)
      assert Array.to_list(array) == ["aa", "bb"]
    end

    test "children longer than the parent needs are bounded too" do
      child = Array.from_list(Type.int32(), [1, 2, 3, 4, 5, 6, 7])
      fsl = Array.new(Type.fixed_size_list(2), length: 2, values: child)
      assert Array.to_list(fsl) == [[1, 2], [3, 4]]

      struct = Array.new(Type.struct(), length: 3, children: [child])
      assert Array.to_list(struct) == [[1], [2], [3]]

      list =
        Array.new(Type.list(),
          length: 2,
          offsets: <<1::little-32, 2::little-32, 4::little-32>>,
          values: child
        )

      assert Array.to_list(list) == [[2], [3, 4]]
    end

    test "buffers too short for the length raise ArgumentError" do
      for array <- [
            Array.new(Type.int32(), length: 3, values: <<0::64>>),
            Array.new(Type.float64(), length: 2, values: <<0::64>>),
            Array.new(Type.utf8(), length: 2, offsets: <<0::64>>, values: ""),
            Array.new(Type.utf8(), length: 1, offsets: <<0::32, 9::little-32>>, values: "abc"),
            Array.new(Type.fixed_size_binary(4), length: 2, values: <<0::32>>),
            Array.new(Type.interval(:day_time), length: 2, values: <<0::64>>),
            Array.new(Type.bool(), length: 9, values: <<0>>),
            Array.new(Type.int8(), length: 9, null_count: 1, validity: <<0>>, values: <<0::72>>),
            Array.new(Type.list(),
              length: 1,
              offsets: <<0::32, 5::little-32>>,
              values: Array.from_list(Type.int8(), [1])
            ),
            Array.new(Type.list(),
              length: 2,
              offsets: <<0::32, 2::little-32, 1::little-32>>,
              values: Array.from_list(Type.int8(), [1, 2])
            )
          ] do
        assert_raise ArgumentError, fn -> Array.to_list(array) end
      end
    end

    test "nested and dictionary conversion is linear" do
      # Each of these took seconds at 80k rows when conversion was
      # quadratic. Measured in reductions, so that a loaded machine
      # cannot make the test fail: four times the rows may cost four
      # times the work (and a little more), not sixteen times.
      convert = fn n ->
        ints =
          Array.new(Type.int32(), length: n * 2, values: :binary.copy(<<7::little-32>>, n * 2))

        offsets = Arrow.Buffer.pack_int32_offsets(List.duplicate(2, n))
        list = Array.new(Type.list(), length: n, offsets: offsets, values: ints)
        fsl = Array.new(Type.fixed_size_list(2), length: n, values: ints)
        struct = Array.new(Type.struct(), length: n * 2, children: [ints, ints])

        entries = Array.new(Type.struct(), length: n * 2, children: [ints, ints])
        map = Array.new(Type.map(), length: n, offsets: offsets, values: entries)

        dictionary = Array.from_list(Type.int32(), Enum.to_list(1..n))
        column = Array.dictionary(0, Array.from_list(Type.int32(), Enum.to_list((n - 1)..0//-1)))

        :erlang.garbage_collect()
        {:reductions, before} = Process.info(self(), :reductions)

        assert hd(Array.to_list(list)) == [7, 7]
        assert hd(Array.to_list(fsl)) == [7, 7]
        assert hd(Array.to_list(struct)) == [7, 7]
        assert hd(Array.to_list(map)) == [{7, 7}, {7, 7}]
        assert hd(Array.to_list(column, %{0 => dictionary})) == n

        {:reductions, after_} = Process.info(self(), :reductions)
        after_ - before
      end

      small = convert.(20_000)
      large = convert.(80_000)
      assert large < small * 6, "#{small} reductions for 20,000 rows, #{large} for 80,000"
    end
  end

  ## ---------------------------------------------------------------------
  ## concat
  ## ---------------------------------------------------------------------

  describe "concat/1" do
    # Cuts `list` into consecutive pieces of the given sizes (cycled).
    defp pieces([], _sizes), do: []

    defp pieces(list, [size | sizes]) do
      {piece, rest} = Enum.split(list, size)
      [piece | pieces(rest, sizes ++ [size])]
    end

    defp assert_full_valid(array, type_or_field, label) do
      opts =
        case type_or_field do
          %{children: _} = field -> [level: :full, field: field]
          _type -> [level: :full]
        end

      assert Arrow.validate(array, opts) == :ok, label
    end

    test "to_list(concat(arrays)) is the concatenation of their lists, for every type" do
      for {label, type, gen} <- cases(),
          values <- value_lists(gen),
          sizes <- [[1], [3, 0, 5], [8], [7, 9, 1], [600]] do
        parts = pieces(values, sizes)

        if parts != [] do
          arrays = Enum.map(parts, &Array.from_list(type, &1))
          result = Array.concat(arrays)

          assert Array.to_list(result) == Enum.flat_map(arrays, &Array.to_list/1), label
          assert Array.to_list(result) == values, label
          assert Array.length(result) == length(values), label
          assert Array.null_count(result) == Enum.count(values, &is_nil/1), label
          assert_full_valid(result, type, label)
        end
      end
    end

    test "inputs may be slices: offsets that do not start at zero, shared buffers" do
      for {label, type, gen} <- cases(), values <- value_lists(gen), length(values) >= 7 do
        whole = Array.from_list(type, values)
        n = length(values)

        # Overlapping and out-of-order slices of one array, at offsets on
        # and off byte boundaries.
        ranges = [{3, n - 3}, {0, 5}, {1, 0}, {n - 2, 2}, {8, max(n - 16, 0)}, {0, n}]
        ranges = Enum.filter(ranges, fn {offset, count} -> offset + count <= n end)
        slices = Enum.map(ranges, fn {offset, count} -> Array.slice(whole, offset, count) end)
        result = Array.concat(slices)

        expected =
          Enum.flat_map(ranges, fn {offset, count} -> Enum.slice(values, offset, count) end)

        assert Array.to_list(result) == expected, label
        assert_full_valid(result, type, label)
      end
    end

    test "validity may be present on some inputs and absent on others" do
      a = Array.from_list(Type.int16(), [1, 2, 3])
      b = Array.from_list(Type.int16(), [nil, 5])
      c = Array.from_list(Type.int16(), [6, 7, 8, 9, 10, 11, 12])

      assert Array.concat([a, b, c]) ==
               Array.from_list(Type.int16(), [1, 2, 3, nil, 5, 6, 7, 8, 9, 10, 11, 12])

      # No nulls anywhere: no bitmap, even when an input carries one.
      with_bitmap = %{a | validity: <<0b111>>}
      assert %{validity: nil, null_count: 0} = Array.concat([with_bitmap, c])

      # Junk in the bits of a bitmap past its array's length does not leak.
      junk = %{b | validity: <<0b11111110>>}
      assert Array.concat([junk, b, a]).validity == <<0b01111010>>
    end

    test "the result is compact and independent of its inputs" do
      whole = Array.from_list(Type.utf8(), ["aa", "bbb", "c", "dddd"])
      result = Array.concat([Array.slice(whole, 1, 2), Array.slice(whole, 3, 1)])

      assert result == Array.from_list(Type.utf8(), ["bbb", "c", "dddd"])
      # (A small binary may sit in a larger allocation of its own: on
      # OTP 27 the eight bytes report 64.)
      assert :binary.referenced_byte_size(result.values) < byte_size(result.values) + 64

      big = Array.from_list(Type.binary(), [:binary.copy("x", 500), :binary.copy("y", 500)])
      result = Array.concat([Array.slice(big, 1, 1), Array.slice(big, 0, 1)])
      assert :binary.referenced_byte_size(result.values) == 1000
      assert :binary.referenced_byte_size(Array.slice(big, 1, 1).values) == 1000
    end

    test "one array, and one array among empty ones, is returned as it is" do
      a = Array.from_list(Type.utf8(), ["a", nil])
      empty = Array.from_list(Type.utf8(), [])

      assert Array.concat([a]) === a
      assert Array.concat([empty, a, empty]) === a
      assert Array.concat([empty, empty]) == empty
    end

    test "null arrays" do
      assert Array.concat([Array.null(2), Array.null(0), Array.null(5)]) == Array.null(7)
    end

    test "dictionary-encoded columns with one id: the indices are concatenated" do
      {i1, dictionary} = Array.dictionary_from_list(Type.utf8(), ["a", "b", nil, "a"])
      i2 = Array.from_list(Type.int32(), [1, 1, 0])
      result = Array.concat([Array.dictionary(3, i1), Array.dictionary(3, i2)])

      assert %{dictionary_id: 3, indices: %{length: 7, null_count: 1}} = result
      assert Array.to_list(result, %{3 => dictionary}) == ["a", "b", nil, "a", "b", "b", "a"]
      assert Arrow.validate(result, level: :full, dictionaries: %{3 => dictionary}) == :ok

      assert_raise ArgumentError, ~r/different types/, fn ->
        Array.concat([Array.dictionary(3, i1), Array.dictionary(4, i2)])
      end

      assert_raise ArgumentError, ~r/different types/, fn ->
        Array.concat([Array.dictionary(3, i1), i2])
      end
    end

    test "dictionary-encoded children of nested arrays" do
      indices = fn values -> Array.dictionary(0, Array.from_list(Type.int8(), values)) end

      list = fn lists ->
        Array.new(Type.list(),
          length: length(lists),
          offsets: Arrow.Buffer.pack_int32_offsets(Enum.map(lists, &length/1)),
          values: indices.(List.flatten(lists))
        )
      end

      dictionaries = %{0 => Array.from_list(Type.utf8(), ["x", "y"])}
      result = Array.concat([list.([[0, 1], []]), list.([[1]]), list.([[nil, 0]])])

      assert Array.to_list(result, dictionaries) == [["x", "y"], [], ["y"], [nil, "x"]]
    end

    test "a type mismatch raises, at any depth" do
      assert_raise ArgumentError, ~r/different types.*bit_width: 32.*bit_width: 64/s, fn ->
        Array.concat([Array.from_list(Type.int32(), [1]), Array.from_list(Type.int64(), [1])])
      end

      assert_raise ArgumentError, ~r/different types/, fn ->
        Array.concat([
          Array.from_list(Type.timestamp(:second), [1]),
          Array.from_list(Type.timestamp(:millisecond), [1])
        ])
      end

      ints = field(Type.list(), [Arrow.field("item", Type.int32())])
      strings = field(Type.list(), [Arrow.field("item", Type.utf8())])

      # Also when the mismatching array is empty.
      for strings_values <- [[["a"]], []] do
        assert_raise ArgumentError, ~r/different types/, fn ->
          Array.concat([Array.from_list(ints, [[1]]), Array.from_list(strings, strings_values)])
        end
      end

      one = field(Type.struct(), [Arrow.field("a", Type.int32())])
      none = field(Type.struct(), [])

      assert_raise ArgumentError, ~r/members/, fn ->
        Array.concat([Array.from_list(one, [[1]]), Array.from_list(none, [[]])])
      end
    end

    test "an empty list, and something that is not a list of arrays, raises" do
      assert_raise ArgumentError, ~r/non-empty list/, fn -> Array.concat([]) end
      assert_raise ArgumentError, ~r/non-empty list/, fn -> Array.concat([1, 2]) end
      assert_raise ArgumentError, ~r/non-empty list/, fn -> Array.concat(Array.null(1)) end
    end

    test "32-bit offsets that would overflow raise" do
      big = 0x4000_0000
      # Two arrays that each claim a gigabyte of values, without holding
      # it: the offsets are all concat/1 looks at before it gives up.
      array = %{
        type: Type.utf8(),
        length: 1,
        null_count: 0,
        validity: nil,
        offsets: <<0::32, big::little-32>>,
        values: <<>>
      }

      assert_raise ArgumentError, ~r/large_ variant/, fn -> Array.concat([array, array]) end
    end

    test "the work is linear in the size of the result" do
      type = Type.utf8()

      part =
        Array.from_list(type, for(i <- 1..200, do: if(rem(i, 7) == 0, do: nil, else: "v#{i}")))

      # 7 slots off a byte boundary, so every bitmap is shifted.
      part = Array.slice(part, 1, 199)

      cost = fn count ->
        arrays = List.duplicate(part, count)
        :erlang.garbage_collect()
        {:reductions, before} = Process.info(self(), :reductions)
        result = Array.concat(arrays)
        {:reductions, after_} = Process.info(self(), :reductions)
        assert result.length == 199 * count
        after_ - before
      end

      small = cost.(200)
      large = cost.(1600)
      # 8 times the input: 8 times the work, not 64 times.
      assert large < small * 16, "#{small} reductions for 200 arrays, #{large} for 1600"
    end
  end
end
