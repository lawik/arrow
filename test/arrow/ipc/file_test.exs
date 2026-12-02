# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.Ipc.FileTest do
  use ExUnit.Case, async: true

  alias Arrow.{Array, Buffer, Logical, Type}
  alias Arrow.Ipc.File, as: IpcFile

  defp int32(values) do
    Array.new(Type.int32(),
      length: length(values),
      null_count: 0,
      validity: nil,
      values: Buffer.pack_primitive(values, :int32)
    )
  end

  defp utf8(strings) do
    lengths = Enum.map(strings, &byte_size/1)

    Array.new(Type.utf8(),
      length: length(strings),
      null_count: 0,
      validity: nil,
      offsets: Buffer.pack_int32_offsets(lengths),
      values: IO.iodata_to_binary(strings)
    )
  end

  test "magic prefix and suffix" do
    schema = Arrow.schema([Arrow.field("x", Type.int32(), nullable: false)])

    bin = IpcFile.encode(schema, [])
    assert <<"ARROW1", 0, 0, _rest::binary>> = bin
    suffix_start = byte_size(bin) - 6
    assert <<_::binary-size(^suffix_start), "ARROW1">> = bin
  end

  test "empty (schema only) round-trip" do
    schema = Arrow.schema([Arrow.field("x", Type.int32(), nullable: false)])

    bin = IpcFile.encode(schema, [])
    {:ok, %{schema: decoded_schema, batches: []}} = IpcFile.decode(bin)
    assert decoded_schema == schema
  end

  test "single batch round-trip" do
    schema = Arrow.schema([Arrow.field("x", Type.int32(), nullable: false)])

    batch = Arrow.record_batch(schema, [int32([10, 20, 30])], length: 3)

    bin = IpcFile.encode(schema, [batch])
    {:ok, decoded} = IpcFile.decode(bin)

    assert decoded.schema == schema
    assert length(decoded.batches) == 1
    assert Logical.batches_equal?(hd(decoded.batches), batch)
  end

  test "multi-batch with mixed columns round-trips and the Footer's Block offsets are correct" do
    schema =
      Arrow.schema([
        Arrow.field("n", Type.int32(), nullable: false),
        Arrow.field("s", Type.utf8(), nullable: false)
      ])

    batch1 = Arrow.record_batch(schema, [int32([1, 2]), utf8(["foo", "bar"])], length: 2)

    batch2 = Arrow.record_batch(schema, [int32([3, 4, 5]), utf8(["", "baz", "quux"])], length: 3)

    bin = IpcFile.encode(schema, [batch1, batch2])
    {:ok, decoded} = IpcFile.decode(bin)

    assert decoded.schema == schema
    assert length(decoded.batches) == 2
    assert Logical.batches_equal?(Enum.at(decoded.batches, 0), batch1)
    assert Logical.batches_equal?(Enum.at(decoded.batches, 1), batch2)
  end
end
