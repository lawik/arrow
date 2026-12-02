# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.HardeningTest do
  @moduledoc """
  Regression tests for hardening fixes in the data-model / JSON /
  comparator layer: dictionary index bounds-checking, padded-buffer
  tolerance, JSON Bool representation, FixedSizeBinary slot bounding,
  and dictionary-permutation equivalence.
  """

  use ExUnit.Case, async: true

  alias Arrow.{Array, Buffer, Json, Logical, Type}

  defp int32(values) do
    Array.new(Type.int32(),
      length: length(values),
      null_count: 0,
      validity: nil,
      values: Buffer.pack_primitive(values, :int32)
    )
  end

  defp utf8(strings) do
    Array.new(Type.utf8(),
      length: length(strings),
      null_count: 0,
      validity: nil,
      offsets: Buffer.pack_int32_offsets(Enum.map(strings, &byte_size/1)),
      values: IO.iodata_to_binary(strings)
    )
  end

  describe "dictionary index bounds-checking" do
    test "out-of-range index raises ArgumentError" do
      array = Array.dictionary(0, int32([0, 3]))
      dicts = %{0 => utf8(["a", "b", "c"])}

      assert_raise ArgumentError,
                   "dictionary index 3 out of bounds for dictionary id 0 of length 3",
                   fn -> Logical.to_list(array, dicts) end
    end

    test "negative index raises ArgumentError" do
      array = Array.dictionary(0, int32([-1]))
      dicts = %{0 => utf8(["a", "b", "c"])}

      assert_raise ArgumentError,
                   "dictionary index -1 out of bounds for dictionary id 0 of length 3",
                   fn -> Logical.to_list(array, dicts) end
    end

    test "in-range indices still resolve" do
      array = Array.dictionary(0, int32([2, 0]))
      dicts = %{0 => utf8(["a", "b", "c"])}

      assert Logical.to_list(array, dicts) == ["c", "a"]
    end
  end

  describe "unpack_primitive/3 at length 0" do
    test "accepts a padded zero-length buffer" do
      padded = <<0, 0, 0, 0, 0, 0, 0, 0>>
      assert Buffer.unpack_primitive(padded, :int32, 0) == []
    end

    test "still accepts the empty buffer" do
      assert Buffer.unpack_primitive(<<>>, :int32, 0) == []
    end
  end

  describe "Bool JSON representation" do
    test "writer emits JSON true/false, not 0/1" do
      schema = Arrow.schema([Arrow.field("b", Type.bool())])

      batch =
        Arrow.record_batch(
          schema,
          [
            Array.new(Type.bool(),
              length: 3,
              null_count: 0,
              validity: nil,
              values: Buffer.pack_bool_values([1, 0, 1])
            )
          ],
          length: 3
        )

      %{"batches" => [%{"columns" => [col]}]} = Json.Writer.write(schema, [batch])
      assert col["DATA"] == [true, false, true]
    end

    test "reader accepts boolean DATA" do
      doc = %{
        "schema" => %{
          "fields" => [
            %{"name" => "b", "type" => %{"name" => "bool"}, "nullable" => true, "children" => []}
          ]
        },
        "batches" => [
          %{
            "count" => 3,
            "columns" => [
              %{
                "name" => "b",
                "count" => 3,
                "VALIDITY" => [1, 1, 1],
                "DATA" => [true, false, true]
              }
            ]
          }
        ]
      }

      assert {:ok, %{batches: [%{columns: [col]}]}} = Json.decode(doc)
      assert Buffer.unpack_bool_values(col.values, 3) == [1, 0, 1]
    end
  end

  describe "FixedSizeBinary JSON writer" do
    test "padded values buffer emits exactly a.length DATA slots" do
      schema = Arrow.schema([Arrow.field("f", Type.fixed_size_binary(2))])

      # Two 2-byte slots followed by 4 bytes of alignment padding: the
      # writer must not turn the padding into phantom slots.
      padded_values = <<1, 2, 3, 4, 0, 0, 0, 0>>

      batch =
        Arrow.record_batch(
          schema,
          [
            Array.new(Type.fixed_size_binary(2),
              length: 2,
              null_count: 0,
              validity: nil,
              values: padded_values
            )
          ],
          length: 2
        )

      %{"batches" => [%{"columns" => [col]}]} = Json.Writer.write(schema, [batch])
      assert col["DATA"] == ["0102", "0304"]
    end
  end

  describe "payloads_equivalent?/2 with permuted dictionaries" do
    test "permuted dictionary plus correspondingly permuted indices compare equal" do
      make_schema = fn id ->
        Arrow.schema([
          Arrow.field("s", Type.utf8(), dictionary: Arrow.dictionary_encoding(id, Type.int32()))
        ])
      end

      schema_a = make_schema.(0)
      schema_b = make_schema.(0)

      # Both payloads logically encode ["a", "b", "c"], but B's
      # dictionary is permuted (and its indices permuted to match).
      dicts_a = %{0 => utf8(["a", "b", "c"])}
      dicts_b = %{0 => utf8(["c", "b", "a"])}

      batch_a = Arrow.record_batch(schema_a, [Array.dictionary(0, int32([0, 1, 2]))], length: 3)

      batch_b = Arrow.record_batch(schema_b, [Array.dictionary(0, int32([2, 1, 0]))], length: 3)

      payload_a = %{schema: schema_a, dictionaries: dicts_a, batches: [batch_a]}
      payload_b = %{schema: schema_b, dictionaries: dicts_b, batches: [batch_b]}

      assert Logical.payloads_equivalent?(payload_a, payload_b)
    end

    test "still unequal when resolved values differ" do
      schema =
        Arrow.schema([
          Arrow.field("s", Type.utf8(), dictionary: Arrow.dictionary_encoding(0, Type.int32()))
        ])

      batch = fn indices ->
        Arrow.record_batch(schema, [Array.dictionary(0, int32(indices))], length: 2)
      end

      payload_a = %{
        schema: schema,
        dictionaries: %{0 => utf8(["a", "b"])},
        batches: [batch.([0, 1])]
      }

      payload_b = %{
        schema: schema,
        dictionaries: %{0 => utf8(["a", "b"])},
        batches: [batch.([1, 0])]
      }

      refute Logical.payloads_equivalent?(payload_a, payload_b)
    end

    test "unequal when a dictionary id is unresolvable in one registry" do
      schema =
        Arrow.schema([
          Arrow.field("s", Type.utf8(), dictionary: Arrow.dictionary_encoding(0, Type.int32()))
        ])

      payload_a = %{schema: schema, dictionaries: %{0 => utf8(["a"])}, batches: []}
      payload_b = %{schema: schema, dictionaries: %{}, batches: []}

      refute Logical.payloads_equivalent?(payload_a, payload_b)
    end
  end
end
