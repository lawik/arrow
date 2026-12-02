# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.LogicalTest do
  use ExUnit.Case, async: true

  alias Arrow.{Array, Buffer, Logical}

  defp int32(values, validity_flags \\ nil) do
    flags = validity_flags || List.duplicate(1, length(values))
    {bitmap, null_count} = Buffer.pack_validity(flags)
    validity = if null_count == 0, do: nil, else: bitmap

    Array.new(Arrow.Type.int32(),
      length: length(values),
      null_count: null_count,
      validity: validity,
      values: Buffer.pack_primitive(values, :int32)
    )
  end

  defp utf8(strings, validity_flags \\ nil) do
    flags = validity_flags || List.duplicate(1, length(strings))
    {bitmap, null_count} = Buffer.pack_validity(flags)
    validity = if null_count == 0, do: nil, else: bitmap
    lengths = Enum.map(strings, &byte_size/1)

    Array.new(Arrow.Type.utf8(),
      length: length(strings),
      null_count: null_count,
      validity: validity,
      offsets: Buffer.pack_int32_offsets(lengths),
      values: IO.iodata_to_binary(strings)
    )
  end

  describe "to_list/1" do
    test "Null produces a list of nils" do
      assert Logical.to_list(Array.null(4)) == [nil, nil, nil, nil]
    end

    test "primitive ints with nulls" do
      assert Logical.to_list(int32([10, 20, 0, 40], [1, 1, 0, 1])) == [10, 20, nil, 40]
    end

    test "Utf8 with nulls" do
      assert Logical.to_list(utf8(["foo", "", "bar"], [1, 0, 1])) == ["foo", nil, "bar"]
    end

    test "Bool" do
      values = Buffer.pack_bool_values([1, 0, 1, 1])
      {bitmap, _} = Buffer.pack_validity([1, 1, 0, 1])

      a = Array.new(Arrow.Type.bool(), length: 4, null_count: 1, validity: bitmap, values: values)
      assert Logical.to_list(a) == [true, false, nil, true]
    end

    test "List<Int32>" do
      child = int32([10, 20, 30, 40, 50])

      list =
        Array.new(Arrow.Type.list(),
          length: 3,
          null_count: 0,
          validity: nil,
          offsets: Buffer.pack_int32_offsets([2, 0, 3]),
          values: child
        )

      assert Logical.to_list(list) == [[10, 20], [], [30, 40, 50]]
    end

    test "Struct<Int32, Utf8>" do
      a =
        Array.new(Arrow.Type.struct(),
          length: 3,
          null_count: 0,
          validity: nil,
          children: [int32([1, 2, 3]), utf8(["a", "b", "c"])]
        )

      assert Logical.to_list(a) == [[1, "a"], [2, "b"], [3, "c"]]
    end

    test "Struct nullability masks the whole row" do
      {bitmap, nc} = Buffer.pack_validity([1, 0, 1])

      a =
        Array.new(Arrow.Type.struct(),
          length: 3,
          null_count: nc,
          validity: bitmap,
          children: [int32([1, 99, 3]), utf8(["a", "junk", "c"])]
        )

      assert Logical.to_list(a) == [[1, "a"], nil, [3, "c"]]
    end

    test "FixedSizeList<Int32, 2>" do
      a =
        Array.new(Arrow.Type.fixed_size_list(2),
          length: 3,
          null_count: 0,
          validity: nil,
          values: int32([1, 2, 3, 4, 5, 6])
        )

      assert Logical.to_list(a) == [[1, 2], [3, 4], [5, 6]]
    end

    test "Map<Utf8, Int32>" do
      entries =
        Array.new(Arrow.Type.struct(),
          length: 4,
          null_count: 0,
          validity: nil,
          children: [utf8(["a", "b", "c", "d"]), int32([1, 2, 3, 4])]
        )

      m =
        Array.new(Arrow.Type.map(false),
          length: 2,
          null_count: 0,
          validity: nil,
          offsets: Buffer.pack_int32_offsets([2, 2]),
          values: entries
        )

      assert Logical.to_list(m) == [[{"a", 1}, {"b", 2}], [{"c", 3}, {"d", 4}]]
    end
  end

  describe "equality" do
    test "two arrays equal when value bytes differ only at null positions" do
      a1 = int32([10, 99, 30], [1, 0, 1])
      # Same logical content but with 0 in the null slot — different bytes,
      # same logical content.
      a2 = int32([10, 0, 30], [1, 0, 1])

      refute a1 == a2
      assert Logical.arrays_equal?(a1, a2)
    end

    test "different non-null values are not equal" do
      a1 = int32([10, 20, 30])
      a2 = int32([10, 99, 30])

      refute Logical.arrays_equal?(a1, a2)
    end

    test "Dictionary<Utf8> resolves indices to values" do
      dict = utf8(["apple", "banana", "cherry"])
      indices = int32([0, 2, 1, 0, nil] |> Enum.map(&if(&1, do: &1, else: 0)), [1, 1, 1, 1, 0])

      array = Arrow.Array.dictionary(0, indices)
      dicts = %{0 => dict}

      assert Logical.to_list(array, dicts) == ["apple", "cherry", "banana", "apple", nil]
    end

    test "Dictionary arrays equal across different dictionary registries when content matches" do
      dict_a = utf8(["x", "y", "z"])
      dict_b = utf8(["x", "y", "z"])

      ix_a = int32([0, 2, 1])
      ix_b = int32([0, 2, 1])

      a = Arrow.Array.dictionary(7, ix_a)
      b = Arrow.Array.dictionary(42, ix_b)

      assert Logical.arrays_equal?(a, b, %{7 => dict_a}, %{42 => dict_b})
    end

    test "Dictionary arrays unequal when underlying values differ" do
      a = Arrow.Array.dictionary(0, int32([0, 1]))
      b = Arrow.Array.dictionary(0, int32([0, 1]))

      refute Logical.arrays_equal?(a, b, %{0 => utf8(["x", "y"])}, %{0 => utf8(["x", "z"])})
    end

    test "nested arrays with different child types are not equal" do
      list = fn type, values ->
        Array.from_list(
          Arrow.field("l", Arrow.Type.list(), children: [Arrow.field("item", type)]),
          values
        )
      end

      values = [[1, 2], nil, [3]]

      assert Logical.arrays_equal?(
               list.(Arrow.Type.int32(), values),
               list.(Arrow.Type.int32(), values)
             )

      refute Logical.arrays_equal?(
               list.(Arrow.Type.int32(), values),
               list.(Arrow.Type.int64(), values)
             )

      refute Logical.equal?(list.(Arrow.Type.int32(), values), list.(Arrow.Type.uint32(), values))
    end

    test "child types are compared at every depth and for every nested layout" do
      build = fn outer, inner ->
        item = Arrow.field("item", inner)

        field =
          case outer do
            :struct ->
              Arrow.field("s", Arrow.Type.struct(),
                children: [Arrow.field("a", Arrow.Type.utf8()), item]
              )

            :fixed_size_list ->
              Arrow.field("f", Arrow.Type.fixed_size_list(1), children: [item])

            :list_of_list ->
              Arrow.field("l", Arrow.Type.list(),
                children: [Arrow.field("item", Arrow.Type.large_list(), children: [item])]
              )

            :map ->
              entries =
                Arrow.field("entries", Arrow.Type.struct(),
                  nullable: false,
                  children: [Arrow.field("key", Arrow.Type.utf8(), nullable: false), item]
                )

              Arrow.field("m", Arrow.Type.map(), children: [entries])
          end

        values =
          case outer do
            :struct -> [["x", 1], nil]
            :fixed_size_list -> [[1], nil]
            :list_of_list -> [[[1], []], nil]
            :map -> [[{"k", 1}], nil]
          end

        Array.from_list(field, values)
      end

      for outer <- [:struct, :fixed_size_list, :list_of_list, :map] do
        a = build.(outer, Arrow.Type.int16())
        assert Logical.arrays_equal?(a, build.(outer, Arrow.Type.int16())), inspect(outer)
        refute Logical.arrays_equal?(a, build.(outer, Arrow.Type.int64())), inspect(outer)

        assert Logical.to_list(a) == Logical.to_list(build.(outer, Arrow.Type.int64())),
               inspect(outer)
      end
    end

    test "structs with a different number of members are not equal" do
      a = Array.new(Arrow.Type.struct(), length: 0, children: [])
      b = Array.new(Arrow.Type.struct(), length: 0, children: [int32([])])
      refute Logical.arrays_equal?(a, b)
    end

    test "dictionary columns compare the type of the dictionary values" do
      idx = int32([0, 1])
      ints = %{0 => int32([1, 2])}
      longs = %{0 => Array.from_list(Arrow.Type.int64(), [1, 2])}

      assert Logical.arrays_equal?(Array.dictionary(0, idx), Array.dictionary(0, idx), ints, ints)

      refute Logical.arrays_equal?(
               Array.dictionary(0, idx),
               Array.dictionary(0, idx),
               ints,
               longs
             )

      # A dictionary-encoded column is not a plain one, whatever it resolves to.
      refute Logical.arrays_equal?(Array.dictionary(0, idx), int32([1, 2]), ints, %{})
    end

    test "NaN and infinity slots are atoms and compare equal to themselves" do
      values = [1.0, :nan, nil, :infinity, :neg_infinity]
      a = Array.from_list(Arrow.Type.float64(), values)
      assert Logical.to_list(a) == values
      assert Logical.arrays_equal?(a, Array.from_list(Arrow.Type.float64(), values))

      # Any NaN payload is the one :nan.
      other_nan = %{
        a
        | values:
            <<1.0::little-float-64, 0xFFF8000000000001::little-64,
              binary_part(a.values, 16, 24)::binary>>
      }

      assert Logical.arrays_equal?(a, other_nan)

      refute Logical.arrays_equal?(
               a,
               Array.from_list(Arrow.Type.float64(), [
                 1.0,
                 :infinity,
                 nil,
                 :infinity,
                 :neg_infinity
               ])
             )

      # Same values, different width: different type.
      refute Logical.arrays_equal?(a, Array.from_list(Arrow.Type.float32(), values))
    end

    test "to_list is Arrow.Array.to_list" do
      a = int32([1, 2, 3], [1, 0, 1])
      assert Logical.to_list(a) == Array.to_list(a)

      assert Logical.to_list(Array.dictionary(0, int32([1, 0])), %{0 => utf8(["a", "b"])}) == [
               "b",
               "a"
             ]
    end

    test "schemas_equivalent? treats dictionary IDs as opaque" do
      schema_a =
        Arrow.schema([
          Arrow.field("d", Arrow.Type.utf8(),
            nullable: true,
            dictionary: Arrow.dictionary_encoding(0, Arrow.Type.int32(), is_ordered: false)
          )
        ])

      schema_b =
        put_in(schema_a.fields, [
          %{
            hd(schema_a.fields)
            | dictionary: Arrow.dictionary_encoding(99, Arrow.Type.int32(), is_ordered: false)
          }
        ])

      refute schema_a == schema_b, "test setup: schemas should differ on dict id"
      assert Logical.schemas_equivalent?(schema_a, schema_b)
    end

    test "schemas_equivalent? ignores Map child field names" do
      map_schema = fn entries, key, value ->
        Arrow.schema([
          Arrow.field("m", Arrow.Type.map(false),
            nullable: true,
            children: [
              Arrow.field(entries, Arrow.Type.struct(),
                nullable: false,
                children: [
                  Arrow.field(key, Arrow.Type.utf8(), nullable: false),
                  Arrow.field(value, Arrow.Type.int32(), nullable: true)
                ]
              )
            ]
          )
        ])
      end

      canonical = map_schema.("entries", "key", "value")
      renamed = map_schema.("some_entries", "some_key", "some_value")

      refute canonical == renamed, "test setup: schemas should differ on child names"
      assert Logical.schemas_equivalent?(canonical, renamed)

      # Everything other than the names still matters.
      stricter = map_schema.("entries", "key", "value")
      [m] = stricter.fields
      [entries] = m.children
      [key, value] = entries.children

      not_nullable =
        Arrow.schema([
          %{m | children: [%{entries | children: [key, %{value | nullable: false}]}]}
        ])

      refute Logical.schemas_equivalent?(canonical, not_nullable)
    end

    test "payloads_equivalent? across renumbered dictionary IDs" do
      base_field = Arrow.field("d", Arrow.Type.utf8(), nullable: true)

      schema_a =
        Arrow.schema([
          %{
            base_field
            | dictionary: Arrow.dictionary_encoding(7, Arrow.Type.int32(), is_ordered: false)
          }
        ])

      schema_b =
        Arrow.schema([
          %{
            base_field
            | dictionary: Arrow.dictionary_encoding(42, Arrow.Type.int32(), is_ordered: false)
          }
        ])

      col_a = Arrow.Array.dictionary(7, int32([0, 2, 1]))
      col_b = Arrow.Array.dictionary(42, int32([0, 2, 1]))

      dict = utf8(["x", "y", "z"])

      payload_a = %{
        schema: schema_a,
        dictionaries: %{7 => dict},
        batches: [Arrow.record_batch(schema_a, [col_a], length: 3)]
      }

      payload_b = %{
        schema: schema_b,
        dictionaries: %{42 => dict},
        batches: [Arrow.record_batch(schema_b, [col_b], length: 3)]
      }

      assert Logical.payloads_equivalent?(payload_a, payload_b)
    end

    test "batches_equal?" do
      schema =
        Arrow.schema([
          Arrow.field("x", Arrow.Type.int32(), nullable: true)
        ])

      a = Arrow.record_batch(schema, [int32([1, 99, 3], [1, 0, 1])], length: 3)
      b = Arrow.record_batch(schema, [int32([1, 0, 3], [1, 0, 1])], length: 3)

      assert Logical.batches_equal?(a, b)
    end
  end
end
