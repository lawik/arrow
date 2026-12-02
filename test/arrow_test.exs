# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule ArrowTest do
  use ExUnit.Case, async: true

  alias Arrow.{Array, Type}

  doctest Arrow
  doctest Arrow.Type
  doctest Arrow.Array

  # Hides a deliberately wrong argument from the compiler's type checker.
  defp opaque(term), do: :erlang.binary_to_term(:erlang.term_to_binary(term))

  describe "the data model is plain maps" do
    test "no constructor returns a struct" do
      int = Array.new(Type.int32(), length: 0, values: <<>>)
      field = Arrow.field("x", Type.int32())
      schema = Arrow.schema([field])

      for value <- [
            Type.int32(),
            int,
            Array.null(0),
            Array.dictionary(0, int),
            field,
            schema,
            Arrow.dictionary_encoding(0, Type.int8()),
            Arrow.record_batch(schema, [int])
          ] do
        assert is_map(value)
        refute is_struct(value)
      end
    end
  end

  describe "Arrow.Type constructors" do
    test "every type is a map with a :name and exactly its parameter keys" do
      assert Type.null() == %{name: :null}
      assert Type.bool() == %{name: :bool}
      assert Type.int(16) == %{name: :int, bit_width: 16, signed: true}
      assert Type.int(16, false) == %{name: :int, bit_width: 16, signed: false}
      assert Type.int8() == Type.int(8, true)
      assert Type.int64() == Type.int(64, true)
      assert Type.uint8() == Type.int(8, false)
      assert Type.uint64() == Type.int(64, false)
      assert Type.floating_point(:single) == %{name: :floating_point, precision: :single}
      assert Type.float32() == Type.floating_point(:single)
      assert Type.float64() == Type.floating_point(:double)
      assert Type.utf8() == %{name: :utf8}
      assert Type.binary() == %{name: :binary}
      assert Type.large_utf8() == %{name: :large_utf8}
      assert Type.large_binary() == %{name: :large_binary}
      assert Type.fixed_size_binary(4) == %{name: :fixed_size_binary, byte_width: 4}
      assert Type.date(:day) == %{name: :date, unit: :day}
      assert Type.date32() == Type.date(:day)
      assert Type.date64() == Type.date(:millisecond)
      assert Type.time(32, :second) == %{name: :time, bit_width: 32, unit: :second}
      assert Type.time32(:millisecond) == Type.time(32, :millisecond)
      assert Type.time64(:nanosecond) == Type.time(64, :nanosecond)
      assert Type.timestamp(:second) == %{name: :timestamp, unit: :second, timezone: nil}

      assert Type.timestamp(:microsecond, "UTC") ==
               %{name: :timestamp, unit: :microsecond, timezone: "UTC"}

      assert Type.duration(:millisecond) == %{name: :duration, unit: :millisecond}
      assert Type.interval(:day_time) == %{name: :interval, unit: :day_time}

      assert Type.decimal(128, 10, 2) ==
               %{name: :decimal, bit_width: 128, precision: 10, scale: 2}

      assert Type.list() == %{name: :list}
      assert Type.large_list() == %{name: :large_list}
      assert Type.fixed_size_list(3) == %{name: :fixed_size_list, list_size: 3}
      assert Type.struct() == %{name: :struct}
      assert Type.map() == %{name: :map, keys_sorted: false}
      assert Type.map(true) == %{name: :map, keys_sorted: true}
    end

    test "invalid parameters raise ArgumentError" do
      for bad <- [
            fn -> Type.int(24) end,
            fn -> Type.int(32, :yes) end,
            fn -> Type.floating_point(:half) end,
            fn -> Type.fixed_size_binary(0) end,
            fn -> Type.date(:second) end,
            fn -> Type.time(32, :nanosecond) end,
            fn -> Type.time64(:second) end,
            fn -> Type.timestamp(:day) end,
            fn -> Type.timestamp(:second, :utc) end,
            fn -> Type.duration(nil) end,
            fn -> Type.interval(:second) end,
            fn -> Type.decimal(16, 5, 2) end,
            fn -> Type.decimal(128, 0, 2) end,
            fn -> Type.fixed_size_list(-1) end,
            fn -> Type.map(nil) end
          ] do
        assert_raise ArgumentError, ~r/invalid parameters for Arrow.Type\./, bad
      end
    end

    test "layout/1 covers every type" do
      assert Type.layout(Type.null()) == :null
      assert Type.layout(Type.bool()) == :bool

      for type <- [
            Type.int8(),
            Type.float64(),
            Type.fixed_size_binary(2),
            Type.date32(),
            Type.time64(:nanosecond),
            Type.timestamp(:second),
            Type.duration(:second),
            Type.interval(:month_day_nano),
            Type.decimal(256, 40, 0)
          ] do
        assert Type.layout(type) == :fixed_width
      end

      for type <- [Type.utf8(), Type.binary(), Type.large_utf8(), Type.large_binary()] do
        assert Type.layout(type) == :variable_binary
      end

      for type <- [Type.list(), Type.large_list(), Type.map()] do
        assert Type.layout(type) == :list
      end

      assert Type.layout(Type.fixed_size_list(2)) == :fixed_size_list
      assert Type.layout(Type.struct()) == :struct
    end

    test "primitive_kind/1 gives the width of single-number slots" do
      assert Type.primitive_kind(Type.int8()) == :int8
      assert Type.primitive_kind(Type.uint64()) == :uint64
      assert Type.primitive_kind(Type.float32()) == :float32
      assert Type.primitive_kind(Type.date32()) == :int32
      assert Type.primitive_kind(Type.date64()) == :int64
      assert Type.primitive_kind(Type.time32(:second)) == :int32
      assert Type.primitive_kind(Type.time64(:microsecond)) == :int64
      assert Type.primitive_kind(Type.timestamp(:second, "UTC")) == :int64
      assert Type.primitive_kind(Type.duration(:second)) == :int64
      assert Type.primitive_kind(Type.interval(:year_month)) == :int32
      assert_raise FunctionClauseError, fn -> Type.primitive_kind(Type.interval(:day_time)) end
      assert_raise FunctionClauseError, fn -> Type.primitive_kind(opaque(Type.utf8())) end
    end
  end

  describe "Arrow.Array constructors" do
    test "new/2 fills null_count and validity and keeps only the layout's keys" do
      child = Array.new(Type.int32(), length: 4, values: <<0::128>>)

      assert Array.new(Type.bool(), length: 3, values: <<0b101>>) ==
               %{type: Type.bool(), length: 3, null_count: 0, validity: nil, values: <<0b101>>}

      assert Array.new(Type.timestamp(:second, "UTC"),
               length: 1,
               null_count: 1,
               validity: <<0>>,
               values: <<0::64>>
             ) ==
               %{
                 type: %{name: :timestamp, unit: :second, timezone: "UTC"},
                 length: 1,
                 null_count: 1,
                 validity: <<0>>,
                 values: <<0::64>>
               }

      assert Array.new(Type.binary(), length: 0, offsets: <<0::32>>, values: <<>>) ==
               %{
                 type: Type.binary(),
                 length: 0,
                 null_count: 0,
                 validity: nil,
                 offsets: <<0::32>>,
                 values: <<>>
               }

      assert Array.new(Type.list(), %{length: 0, offsets: <<0::32>>, values: child}) ==
               %{
                 type: Type.list(),
                 length: 0,
                 null_count: 0,
                 validity: nil,
                 offsets: <<0::32>>,
                 values: child
               }

      assert Array.new(Type.fixed_size_list(2), length: 2, values: child) ==
               %{
                 type: Type.fixed_size_list(2),
                 length: 2,
                 null_count: 0,
                 validity: nil,
                 values: child
               }

      assert Array.new(Type.struct(), length: 4, children: [child]) ==
               %{type: Type.struct(), length: 4, null_count: 0, validity: nil, children: [child]}

      assert Array.new(Type.null(), length: 5) == %{type: Type.null(), length: 5, null_count: 5}
      assert Array.null(5) == Array.new(Type.null(), length: 5)
    end

    test "new/2 raises ArgumentError on missing or foreign keys and bad types" do
      assert_raise ArgumentError, ~r/requires :length/, fn ->
        Array.new(Type.int32(), values: <<>>)
      end

      assert_raise ArgumentError, ~r/requires :values/, fn ->
        Array.new(Type.int32(), length: 0)
      end

      assert_raise ArgumentError, ~r/requires :offsets/, fn ->
        Array.new(Type.utf8(), length: 0, values: <<>>)
      end

      assert_raise ArgumentError, ~r/requires :children/, fn ->
        Array.new(Type.struct(), length: 0)
      end

      assert_raise ArgumentError, ~r/has no keys \[:unit\]/, fn ->
        Array.new(Type.timestamp(:second), length: 0, values: <<>>, unit: :second)
      end

      assert_raise ArgumentError, ~r/has no keys \[:offsets\]/, fn ->
        Array.new(Type.int32(), length: 0, offsets: <<>>, values: <<>>)
      end

      assert_raise ArgumentError, ~r/has no keys/, fn ->
        Array.new(Type.null(), length: 1, validity: nil)
      end

      assert_raise ArgumentError, ~r/non-negative integer/, fn ->
        Array.new(Type.int32(), length: -1, values: <<>>)
      end

      assert_raise ArgumentError, ~r/expected an Arrow.Type map/, fn ->
        Array.new(opaque(:int32), length: 0, values: <<>>)
      end

      assert_raise ArgumentError, ~r/expected an Arrow.Type map/, fn ->
        Array.new(%{name: :int33}, length: 0, values: <<>>)
      end

      assert_raise ArgumentError, fn -> Array.null(-1) end
    end

    test "dictionary/2 wraps an :int indices array" do
      indices = Array.new(Type.int8(), length: 2, values: <<0, 1>>)
      assert Array.dictionary(3, indices) == %{dictionary_id: 3, indices: indices}

      assert_raise ArgumentError, fn -> Array.dictionary(-1, indices) end

      assert_raise ArgumentError, fn ->
        Array.dictionary(0, Array.new(Type.utf8(), length: 0, offsets: <<0::32>>, values: <<>>))
      end
    end

    test "length/1 and null_count/1 read every shape" do
      indices =
        Array.new(Type.int8(), length: 2, null_count: 1, validity: <<1>>, values: <<0, 0>>)

      assert Array.length(indices) == 2
      assert Array.null_count(indices) == 1
      assert Array.length(Array.null(4)) == 4
      assert Array.null_count(Array.null(4)) == 4
      assert Array.length(Array.dictionary(0, indices)) == 2
      assert Array.null_count(Array.dictionary(0, indices)) == 1
    end
  end

  describe "schema, field, dictionary_encoding and record_batch constructors" do
    test "fill every default" do
      assert Arrow.field("x", Type.utf8()) ==
               %{
                 name: "x",
                 type: %{name: :utf8},
                 nullable: true,
                 children: [],
                 metadata: %{},
                 dictionary: nil
               }

      assert Arrow.dictionary_encoding(1, Type.int16()) ==
               %{id: 1, index_type: Type.int16(), is_ordered: false}

      assert Arrow.schema([]) == %{fields: [], metadata: %{}}

      assert Arrow.record_batch(Arrow.schema([]), []) == %{
               schema: Arrow.schema([]),
               length: 0,
               columns: []
             }
    end

    test "take every option" do
      encoding = Arrow.dictionary_encoding(1, Type.uint8(), is_ordered: true)
      child = Arrow.field("item", Type.int32(), nullable: false)

      field =
        Arrow.field("x", Type.list(),
          nullable: false,
          children: [child],
          metadata: %{"a" => "b"},
          dictionary: encoding
        )

      assert field == %{
               name: "x",
               type: Type.list(),
               nullable: false,
               children: [child],
               metadata: %{"a" => "b"},
               dictionary: %{id: 1, index_type: Type.uint8(), is_ordered: true}
             }

      schema = Arrow.schema([field], metadata: %{"k" => "v"})
      assert schema == %{fields: [field], metadata: %{"k" => "v"}}

      column = Array.null(3)
      assert Arrow.record_batch(schema, [column]).length == 3
      assert Arrow.record_batch(schema, [column], length: 7).length == 7
    end

    test "raise ArgumentError on invalid parameters" do
      schema = Arrow.schema([])

      for bad <- [
            fn -> Arrow.field(:x, Type.utf8()) end,
            fn -> Arrow.field("x", :utf8) end,
            fn -> Arrow.field("x", Type.utf8(), nullable: nil) end,
            fn -> Arrow.field("x", Type.utf8(), children: :none) end,
            fn -> Arrow.field("x", Type.utf8(), metadata: []) end,
            fn -> Arrow.field("x", Type.utf8(), dictionary: 0) end,
            fn -> Arrow.field("x", Type.utf8(), nulable: true) end,
            fn -> Arrow.dictionary_encoding(-1, Type.int8()) end,
            fn -> Arrow.dictionary_encoding(0, Type.utf8()) end,
            fn -> Arrow.dictionary_encoding(0, Type.int8(), is_ordered: 1) end,
            fn -> Arrow.schema(opaque(:fields)) end,
            fn -> Arrow.schema([], metadata: nil) end,
            fn -> Arrow.schema([], meta: %{}) end,
            fn -> Arrow.record_batch(%{}, []) end,
            fn -> Arrow.record_batch(schema, :columns) end,
            fn -> Arrow.record_batch(schema, [], length: -1) end,
            fn -> Arrow.record_batch(schema, [], rows: 1) end
          ] do
        assert_raise ArgumentError, bad
      end
    end

    test "value_field/1 strips the dictionary annotation" do
      field = Arrow.field("x", Type.utf8(), dictionary: Arrow.dictionary_encoding(0, Type.int8()))
      assert Arrow.value_field(field) == Arrow.field("x", Type.utf8())
    end

    test "find_by_dictionary_id/2 walks nested fields of a schema or a field list" do
      inner =
        Arrow.field("item", Type.utf8(), dictionary: Arrow.dictionary_encoding(5, Type.int8()))

      outer = Arrow.field("l", Type.list(), children: [inner])
      schema = Arrow.schema([Arrow.field("n", Type.int32()), outer])

      assert Arrow.find_by_dictionary_id(schema, 5) == inner
      assert Arrow.find_by_dictionary_id([outer], 5) == inner
      assert Arrow.find_by_dictionary_id(schema, 6) == nil
    end
  end

  describe "Arrow.Logical.equal?/2 without struct tags" do
    test "tells record batches from arrays and compares array types" do
      a = Array.new(Type.int32(), length: 1, values: <<1::little-32>>)
      b = Array.new(Type.uint32(), length: 1, values: <<1::little-32>>)
      schema = Arrow.schema([Arrow.field("x", Type.int32())])

      assert Arrow.Logical.equal?(a, a)
      refute Arrow.Logical.equal?(a, b)

      assert Arrow.Logical.equal?(
               Arrow.record_batch(schema, [a]),
               Arrow.record_batch(schema, [a])
             )

      refute Arrow.Logical.equal?(
               Arrow.record_batch(schema, [a]),
               Arrow.record_batch(schema, [a, a])
             )
    end
  end
end
