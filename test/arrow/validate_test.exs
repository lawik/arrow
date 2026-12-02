# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.ValidateTest do
  @moduledoc """
  `Arrow.validate/2`: the structural validation shared by the IPC
  encoders and decoders.
  """

  use ExUnit.Case, async: true

  alias Arrow.{Array, Buffer, Type}

  defp int32(values, attrs \\ []) do
    Array.new(
      Type.int32(),
      [length: length(values), values: Buffer.pack_primitive(values, :int32)] ++ attrs
    )
  end

  defp utf8(strings) do
    Array.new(Type.utf8(),
      length: length(strings),
      offsets: Buffer.pack_int32_offsets(Enum.map(strings, &byte_size/1)),
      values: IO.iodata_to_binary(strings)
    )
  end

  defp batch(fields, columns, opts \\ []),
    do: Arrow.record_batch(Arrow.schema(fields), columns, opts)

  defp error(subject, opts \\ []) do
    assert {:error, reason} = Arrow.validate(subject, opts)
    assert is_binary(reason)
    reason
  end

  defp dict_field(id \\ 0, index_type \\ Type.int8()) do
    Arrow.field("d", Type.utf8(), dictionary: Arrow.dictionary_encoding(id, index_type))
  end

  defp int8(values),
    do:
      Array.new(Type.int8(), length: length(values), values: Buffer.pack_primitive(values, :int8))

  describe "a sound batch" do
    test "passes at both levels" do
      {validity, 1} = Buffer.pack_validity([1, 0, 1])

      fields = [
        Arrow.field("i", Type.int32()),
        Arrow.field("s", Type.utf8()),
        Arrow.field("b", Type.bool()),
        Arrow.field("n", Type.null()),
        Arrow.field("l", Type.list(), children: [Arrow.field("item", Type.int32())]),
        Arrow.field("f", Type.fixed_size_list(2), children: [Arrow.field("item", Type.int32())]),
        Arrow.field("st", Type.struct(), children: [Arrow.field("a", Type.int32())]),
        dict_field()
      ]

      columns = [
        int32([1, 0, 3], null_count: 1, validity: validity),
        utf8(["a", "", "ccc"]),
        Array.new(Type.bool(), length: 3, values: Buffer.pack_bool_values([1, 0, 1])),
        Array.null(3),
        Array.new(Type.list(),
          length: 3,
          offsets: Buffer.pack_int32_offsets([2, 0, 1]),
          values: int32([1, 2, 3])
        ),
        Array.new(Type.fixed_size_list(2), length: 3, values: int32([1, 2, 3, 4, 5, 6])),
        Array.new(Type.struct(), length: 3, children: [int32([7, 8, 9])]),
        Array.dictionary(0, int8([1, 0, 1]))
      ]

      batch = batch(fields, columns)

      assert :ok = Arrow.validate(batch)
      assert :ok = Arrow.validate(batch, level: :full)
      assert :ok = Arrow.validate(batch, level: :full, dictionaries: %{0 => utf8(["x", "y"])})
    end

    test "zero rows and zero columns" do
      assert :ok = Arrow.validate(batch([], []))

      assert :ok =
               Arrow.validate(batch([Arrow.field("s", Type.utf8())], [utf8([])]), level: :full)
    end

    test "buffers may be longer than the length requires" do
      column = Array.new(Type.int32(), length: 1, values: <<1::little-32, 0::32>>)
      assert :ok = Arrow.validate(batch([Arrow.field("i", Type.int32())], [column]))
    end
  end

  describe "batch shape" do
    test "column count differs from the schema" do
      batch = %{schema: Arrow.schema([Arrow.field("i", Type.int32())]), length: 0, columns: []}
      assert error(batch) =~ "0 columns but its schema has 1 fields"
    end

    test "column length differs from the batch length" do
      batch = batch([Arrow.field("i", Type.int32())], [int32([1, 2])], length: 5)
      assert error(batch) == ~s|column 0 ("i"): has 2 slots, expected 5|
    end

    test "column type differs from the field type" do
      batch = batch([Arrow.field("n", Type.int64())], [utf8(["a", "b"])])

      assert error(batch) =~
               ~s|column 0 ("n"): array type %{name: :utf8} does not match field type|
    end

    test "type parameters are part of the type" do
      column = Array.new(Type.timestamp(:second), length: 0, values: <<>>)
      batch = batch([Arrow.field("t", Type.timestamp(:millisecond))], [column])
      assert error(batch) =~ "does not match field type"
    end

    test "things that are not a batch or an array" do
      assert error(%{schema: 1, columns: 2}) =~ "expected a record batch map"
      assert error(nil) =~ "expected an array map"
      assert error(%{}) =~ "expected an array map"
      assert error(%{type: Type.int32()}) =~ "requires :length and :null_count"

      assert error(batch([Arrow.field("i", Type.int32())], [%{}], length: 1)) =~
               "expected an array map"
    end

    test "an unknown level raises" do
      assert_raise ArgumentError, ~r/:level must be :basic or :full/, fn ->
        Arrow.validate(int32([1]), level: :paranoid)
      end
    end
  end

  describe "counts and validity" do
    test "null_count outside 0..length" do
      assert error(%{int32([1, 2]) | null_count: 3}) =~ "null_count 3 is outside 0..2"
      assert error(%{int32([1, 2]) | null_count: -1}) =~ "null_count -1 is outside 0..2"
      assert error(%{int32([1, 2]) | length: -2}) =~ "length must be a non-negative integer"
    end

    test "nulls without a validity bitmap" do
      assert error(int32([1, 2], null_count: 1)) =~
               "null_count is 1 but there is no validity bitmap"
    end

    test "validity bitmap too short" do
      array =
        Array.new(Type.int32(), length: 9, null_count: 1, validity: <<0xFE>>, values: <<0::288>>)

      assert error(array) == "validity bitmap is 1 bytes, 9 slots require 2"
    end

    test "a :null array has only nulls" do
      assert error(%{Array.null(3) | null_count: 0}) =~ "must have null_count 3"
    end

    test "the full level counts the nulls in the bitmap" do
      {validity, 2} = Buffer.pack_validity([1, 0, 0, 1, 1, 1, 1, 1, 1, 1])
      array = int32(Enum.to_list(1..10), null_count: 1, validity: validity)

      assert :ok = Arrow.validate(array)
      assert error(array, level: :full) == "null_count is 1 but the validity bitmap has 2 nulls"
      assert :ok = Arrow.validate(%{array | null_count: 2}, level: :full)
    end
  end

  describe "buffer sizes" do
    test "fixed-width values shorter than the length requires" do
      array = Array.new(Type.int64(), length: 1000, values: <<1::little-64>>)
      assert error(array) == "values buffer is 8 bytes, 1000 slots require 8000"
    end

    test "every fixed-width type has its width" do
      for {type, width} <- [
            {Type.int8(), 1},
            {Type.uint16(), 2},
            {Type.float32(), 4},
            {Type.float64(), 8},
            {Type.date32(), 4},
            {Type.date64(), 8},
            {Type.time32(:second), 4},
            {Type.time64(:nanosecond), 8},
            {Type.timestamp(:second), 8},
            {Type.duration(:second), 8},
            {Type.interval(:year_month), 4},
            {Type.interval(:day_time), 8},
            {Type.interval(:month_day_nano), 16},
            {Type.decimal(128, 10, 2), 16},
            {Type.decimal(256, 10, 2), 32},
            {Type.fixed_size_binary(3), 3}
          ] do
        ok = Array.new(type, length: 2, values: :binary.copy(<<0>>, 2 * width))
        short = Array.new(type, length: 2, values: :binary.copy(<<0>>, 2 * width - 1))

        assert :ok = Arrow.validate(ok), inspect(type)
        assert error(short) =~ "2 slots require #{2 * width}"
      end
    end

    test "bool values shorter than ceil(n / 8)" do
      array = Array.new(Type.bool(), length: 9, values: <<0xFF>>)
      assert error(array) == "values buffer is 1 bytes, 9 slots require 2"
    end

    test "buffers that are not binaries" do
      assert error(%{int32([1]) | values: [1]}) == "values must be a binary"
      assert error(%{utf8(["a"]) | offsets: nil}) == "offsets must be a binary"
      assert error(%{int32([1]) | validity: :all}) =~ "validity must be a binary or nil"
    end

    test "type parameters without a layout" do
      array = %{
        type: %{name: :int, bit_width: 24, signed: true},
        length: 0,
        null_count: 0,
        validity: nil,
        values: <<>>
      }

      assert error(array) =~ "unknown type or invalid type parameters"
      assert error(%{array | type: %{name: :fixed_size_binary, byte_width: 0}}) =~ "unknown type"
      assert error(%{array | type: %{name: :mystery}}) =~ "unknown type"
    end
  end

  describe "offsets" do
    test "offsets buffer shorter than (n + 1) entries" do
      array = %{utf8(["a", "b"]) | offsets: <<0::32, 1::little-32>>}
      assert error(array) == "offsets buffer is 8 bytes, 2 slots require 12"

      large =
        Array.new(Type.large_utf8(), length: 1, offsets: <<0::64, 1::little-32>>, values: "a")

      assert error(large) == "offsets buffer is 12 bytes, 1 slots require 16"
    end

    test "last offset beyond the values" do
      array = %{utf8(["a", "b"]) | offsets: <<0::little-32, 900::little-32, 5::little-32>>}
      assert error(array) == "last offset 5 is beyond the 2 values bytes"
    end

    test "negative or reversed ends" do
      assert error(%{utf8(["a"]) | offsets: <<-1::little-signed-32, 1::little-32>>}) =~
               "offsets run from -1 to 1"

      assert error(%{utf8(["a"]) | offsets: <<1::little-32, 0::little-32>>}) =~
               "offsets run from 1 to 0"
    end

    test "offsets that go backwards in between are caught by the full level only" do
      array = %{
        utf8(["a", "b", "c"])
        | offsets: <<0::little-32, 3::little-32, 1::little-32, 3::little-32>>
      }

      assert :ok = Arrow.validate(array)
      assert error(array, level: :full) == "offsets are not monotonically non-decreasing"
    end

    test "list offsets are bounded by the child length" do
      list =
        Array.new(Type.list(),
          length: 1,
          offsets: <<0::32, 4::little-32>>,
          values: int32([1, 2, 3])
        )

      assert error(list) == "last offset 4 is beyond the 3 child slots"

      large =
        Array.new(Type.large_list(),
          length: 1,
          offsets: <<0::64, 3::little-64>>,
          values: int32([1, 2, 3])
        )

      assert :ok = Arrow.validate(large, level: :full)
    end
  end

  describe "children" do
    test "list child is validated against the child field" do
      field = Arrow.field("l", Type.list(), children: [Arrow.field("item", Type.int64())])

      list =
        Array.new(Type.list(), length: 1, offsets: <<0::32, 1::little-32>>, values: int32([1]))

      assert :ok = Arrow.validate(list)
      assert error(list, field: field) =~ "list child: array type"
      assert error(list, field: %{field | children: []}) =~ "exactly one child field"
    end

    test "list child is validated itself" do
      child = Array.new(Type.int32(), length: 5, values: <<0::32>>)
      list = Array.new(Type.list(), length: 1, offsets: <<0::32, 1::little-32>>, values: child)
      assert error(list) == "list child: values buffer is 4 bytes, 5 slots require 20"
    end

    test "fixed-size list child must hold length * list_size slots" do
      array = Array.new(Type.fixed_size_list(2), length: 3, values: int32([1, 2, 3, 4, 5]))
      assert error(array) == "list child: has 5 slots, expected 6"
    end

    test "struct children must have the struct's length" do
      array = Array.new(Type.struct(), length: 3, children: [int32([1, 2, 3]), int32([1, 2])])
      assert error(array) == "child 1: has 2 slots, expected 3"
    end

    test "struct children must match the field's children" do
      field = Arrow.field("s", Type.struct(), children: [Arrow.field("a", Type.int32())])
      two = Array.new(Type.struct(), length: 1, children: [int32([1]), int32([2])])
      wrong = Array.new(Type.struct(), length: 1, children: [utf8(["a"])])

      assert error(two, field: field) == "struct array has 2 children, its field has 1"
      assert error(wrong, field: field) =~ ~s|child 0 ("a"): array type|
    end

    test "a map's child is a struct of keys and values" do
      entries = Array.new(Type.struct(), length: 1, children: [utf8(["k"]), int32([1])])
      map = Array.new(Type.map(), length: 1, offsets: <<0::32, 1::little-32>>, values: entries)

      assert :ok = Arrow.validate(map, level: :full)
      assert error(%{map | values: int32([1])}) =~ "must be a :struct array of keys and values"
    end
  end

  describe "dictionary-encoded columns" do
    test "the column must match the field's dictionary id and index type" do
      column = Array.dictionary(0, int8([0]))

      assert :ok = Arrow.validate(batch([dict_field(0)], [column]))

      assert error(batch([dict_field(1)], [column])) =~
               "references dictionary id 0, the field declares 1"

      assert error(batch([dict_field(0, Type.int16())], [column])) =~
               "do not have the field's index type"
    end

    test "dictionary-encoded on one side only" do
      assert error(batch([Arrow.field("d", Type.utf8())], [Array.dictionary(0, int8([0]))])) =~
               "array is dictionary-encoded but its field is not"

      assert error(batch([dict_field()], [utf8(["a"])])) =~
               "field is dictionary-encoded but the array is not"
    end

    test "the indices are validated as an array" do
      indices = Array.new(Type.int8(), length: 4, values: <<0>>)

      assert error(%{dictionary_id: 0, indices: indices}) =~
               "dictionary indices: values buffer is 1 bytes"

      assert error(%{dictionary_id: 0, indices: utf8(["a"])}) =~ "must be an :int array"
    end

    test "the full level bounds-checks indices against the registry" do
      dictionaries = %{0 => utf8(["a", "b", "c"])}
      column = Array.dictionary(0, int8([0, 3]))

      assert :ok = Arrow.validate(column, dictionaries: dictionaries)
      assert :ok = Arrow.validate(column, level: :full)

      assert error(column, level: :full, dictionaries: dictionaries) ==
               "dictionary index 3 at slot 1 is out of bounds for dictionary id 0 of length 3"

      assert error(Array.dictionary(0, int8([-1])), level: :full, dictionaries: dictionaries) =~
               "dictionary index -1 at slot 0"

      assert error(column, level: :full, dictionaries: %{}) == "no dictionary registered for id 0"
    end

    test "unsigned and wide indices are read with their own type" do
      dictionaries = %{0 => utf8(["a", "b"])}
      uint8 = Array.new(Type.uint8(), length: 1, values: <<255>>)
      int64 = Array.new(Type.int64(), length: 2, values: <<1::little-64, 2::little-64>>)

      assert error(Array.dictionary(0, uint8), level: :full, dictionaries: dictionaries) =~
               "index 255"

      assert error(Array.dictionary(0, int64), level: :full, dictionaries: dictionaries) =~
               "index 2 at slot 1"
    end

    test "a null slot may hold any index" do
      {validity, 1} = Buffer.pack_validity([1, 0])

      indices =
        Array.new(Type.int8(), length: 2, null_count: 1, validity: validity, values: <<1, 99>>)

      assert :ok =
               Arrow.validate(Array.dictionary(0, indices),
                 level: :full,
                 dictionaries: %{0 => utf8(["a", "b"])}
               )
    end
  end
end
