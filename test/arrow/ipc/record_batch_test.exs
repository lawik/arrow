# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.Ipc.RecordBatchTest do
  use ExUnit.Case, async: true

  alias Arrow.{Array, Buffer, Type}
  alias Arrow.Ipc.{Metadata, Stream}

  defp encoded_array(:int32, values, validity_flags) do
    {bitmap, null_count} = Buffer.pack_validity(validity_flags)
    # Canonicalize: validity is nil when there are no nulls. Matches what the
    # decoder produces and what real Arrow producers emit.
    validity = if null_count == 0, do: nil, else: bitmap

    Array.new(Type.int32(),
      length: length(values),
      null_count: null_count,
      validity: validity,
      values: Buffer.pack_primitive(values, :int32)
    )
  end

  defp encoded_array(:utf8, strings) do
    lengths = Enum.map(strings, &byte_size/1)

    Array.new(Type.utf8(),
      length: length(strings),
      null_count: 0,
      validity: nil,
      offsets: Buffer.pack_int32_offsets(lengths),
      values: IO.iodata_to_binary(strings)
    )
  end

  defp round_trip(%{schema: _, columns: _} = batch) do
    {frame, meta_len, body_len} = Stream.record_batch_message_frame(batch)
    frame = IO.iodata_to_binary(frame)
    assert byte_size(frame) == meta_len + body_len
    # Body should be 8-byte aligned in total length.
    assert rem(body_len, 8) == 0

    metadata = binary_part(frame, 8, meta_len - 8)
    body = binary_part(frame, meta_len, body_len)
    message = Metadata.decode_message(metadata)
    assert %{header: {:RecordBatch, %{length: row_count}}, bodyLength: ^body_len} = message
    assert row_count == batch.length

    assert Stream.read_record_batch(message, body, batch.schema, []) == batch
  end

  test "Int32 column" do
    schema = Arrow.schema([Arrow.field("x", Type.int32(), nullable: true)])

    column = encoded_array(:int32, [1, -2, 3, 0, 5], [1, 1, 0, 0, 1])

    round_trip(Arrow.record_batch(schema, [column], length: 5))
  end

  test "two columns: Int32 + Utf8" do
    schema =
      Arrow.schema([
        Arrow.field("n", Type.int32(), nullable: false),
        Arrow.field("name", Type.utf8(), nullable: true)
      ])

    int_col = encoded_array(:int32, [10, 20, 30], [1, 1, 1])
    utf_col = encoded_array(:utf8, ["foo", "bar", "baz"])

    round_trip(Arrow.record_batch(schema, [int_col, utf_col], length: 3))
  end

  test "Null column carries length only" do
    schema = Arrow.schema([Arrow.field("n", Type.null(), nullable: true)])
    batch = Arrow.record_batch(schema, [Array.null(7)], length: 7)

    round_trip(batch)
  end

  test "Bool column with nulls" do
    schema = Arrow.schema([Arrow.field("b", Type.bool(), nullable: true)])
    {validity, nc} = Buffer.pack_validity([1, 0, 1, 1])
    values = Buffer.pack_bool_values([1, 0, 0, 1])

    column = Array.new(Type.bool(), length: 4, null_count: nc, validity: validity, values: values)

    round_trip(Arrow.record_batch(schema, [column], length: 4))
  end

  test "Float64 column without nulls (validity omitted)" do
    schema =
      Arrow.schema([
        Arrow.field("f", Type.float64(), nullable: false)
      ])

    column =
      Array.new(Type.float64(),
        length: 3,
        null_count: 0,
        validity: nil,
        values: Buffer.pack_primitive([3.14, 2.71, 1.41], :float64)
      )

    round_trip(Arrow.record_batch(schema, [column], length: 3))
  end

  test "List<Int32>" do
    schema =
      Arrow.schema([
        Arrow.field("l", Type.list(),
          nullable: true,
          children: [
            Arrow.field("item", Type.int32(), nullable: true)
          ]
        )
      ])

    inner = encoded_array(:int32, [10, 20, 30, 40, 50], [1, 1, 1, 1, 1])

    list_col =
      Array.new(Type.list(),
        length: 3,
        null_count: 0,
        validity: nil,
        offsets: Buffer.pack_int32_offsets([2, 0, 3]),
        values: inner
      )

    round_trip(Arrow.record_batch(schema, [list_col], length: 3))
  end

  test "Struct<Int32, Utf8>" do
    schema =
      Arrow.schema([
        Arrow.field("s", Type.struct(),
          nullable: true,
          children: [
            Arrow.field("n", Type.int32(), nullable: false),
            Arrow.field("name", Type.utf8(), nullable: true)
          ]
        )
      ])

    int_child = encoded_array(:int32, [1, 2], [1, 1])
    utf_child = encoded_array(:utf8, ["foo", "barbar"])

    struct_col =
      Array.new(Type.struct(),
        length: 2,
        null_count: 0,
        validity: nil,
        children: [int_child, utf_child]
      )

    round_trip(Arrow.record_batch(schema, [struct_col], length: 2))
  end

  test "FixedSizeBinary" do
    schema =
      Arrow.schema([
        Arrow.field("f", Type.fixed_size_binary(3), nullable: true)
      ])

    column =
      Array.new(Type.fixed_size_binary(3),
        length: 2,
        null_count: 0,
        validity: nil,
        values: <<0xDE, 0xAD, 0xBE, 0xCA, 0xFE, 0xBA>>
      )

    round_trip(Arrow.record_batch(schema, [column], length: 2))
  end

  test "Decimal128" do
    schema =
      Arrow.schema([
        Arrow.field("d", Type.decimal(128, 18, 4), nullable: true)
      ])

    values =
      [12_345, -67_890, 0]
      |> Enum.reduce(<<>>, fn v, acc -> <<acc::binary, v::little-signed-128>> end)

    column =
      Array.new(Type.decimal(128, 18, 4), length: 3, null_count: 0, validity: nil, values: values)

    round_trip(Arrow.record_batch(schema, [column], length: 3))
  end
end
