# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.Ipc.MetadataTest do
  use ExUnit.Case, async: true

  alias Arrow.Ipc.Metadata
  alias Arrow.Type

  defp round_trip(%{fields: _, metadata: _} = schema) do
    binary = Metadata.encode_message({:Schema, Metadata.schema_to_fb(schema)}, 0)
    assert is_binary(binary)
    assert byte_size(binary) > 0
    assert %{header: {:Schema, fb_schema}, bodyLength: 0} = Metadata.decode_message(binary)
    assert Metadata.schema_from_fb(fb_schema) == schema
    binary
  end

  describe "Tier 1 types round-trip through FB" do
    test "Null, Bool, primitive integers, floats" do
      schema =
        Arrow.schema([
          Arrow.field("n", Type.null(), nullable: true),
          Arrow.field("b", Type.bool(), nullable: true),
          Arrow.field("i8", Type.int8(), nullable: false),
          Arrow.field("i16", Type.int16(), nullable: false),
          Arrow.field("i32", Type.int32(), nullable: false),
          Arrow.field("i64", Type.int64(), nullable: false),
          Arrow.field("u8", Type.uint8(), nullable: false),
          Arrow.field("u16", Type.uint16(), nullable: false),
          Arrow.field("u32", Type.uint32(), nullable: false),
          Arrow.field("u64", Type.uint64(), nullable: false),
          Arrow.field("f32", Type.float32(), nullable: false),
          Arrow.field("f64", Type.float64(), nullable: false)
        ])

      round_trip(schema)
    end

    test "Utf8, Binary" do
      schema =
        Arrow.schema([
          Arrow.field("s", Type.utf8(), nullable: true),
          Arrow.field("b", Type.binary(), nullable: true)
        ])

      round_trip(schema)
    end

    test "Date32, Date64, Timestamp with and without timezone" do
      schema =
        Arrow.schema([
          Arrow.field("d32", Type.date32(), nullable: true),
          Arrow.field("d64", Type.date64(), nullable: true),
          Arrow.field("ts_naive", Type.timestamp(:microsecond), nullable: false),
          Arrow.field("ts_utc", Type.timestamp(:nanosecond, "UTC"), nullable: false)
        ])

      round_trip(schema)
    end

    test "List of Int32" do
      schema =
        Arrow.schema([
          Arrow.field("l", Type.list(),
            nullable: true,
            children: [
              Arrow.field("item", Type.int32(), nullable: true)
            ]
          )
        ])

      round_trip(schema)
    end

    test "Struct of Int32 + Utf8" do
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

      round_trip(schema)
    end
  end

  describe "Tier 2 types round-trip through FB" do
    test "Time32, Time64" do
      schema =
        Arrow.schema([
          Arrow.field("t32", Type.time(32, :second), nullable: true),
          Arrow.field("t64", Type.time(64, :nanosecond), nullable: true)
        ])

      round_trip(schema)
    end

    test "Duration" do
      schema =
        Arrow.schema([
          Arrow.field("d", Type.duration(:microsecond), nullable: false)
        ])

      round_trip(schema)
    end

    test "FixedSizeBinary, FixedSizeList" do
      schema =
        Arrow.schema([
          Arrow.field("fsb", Type.fixed_size_binary(16), nullable: true),
          Arrow.field("fsl", Type.fixed_size_list(4),
            nullable: true,
            children: [
              Arrow.field("item", Type.int32(), nullable: false)
            ]
          )
        ])

      round_trip(schema)
    end

    test "Decimal128" do
      schema =
        Arrow.schema([
          Arrow.field("d", Type.decimal(128, 18, 4), nullable: true)
        ])

      round_trip(schema)
    end

    test "Map<Utf8, Int32>" do
      schema =
        Arrow.schema([
          Arrow.field("m", Type.map(false),
            nullable: true,
            children: [
              Arrow.field("entries", Type.struct(),
                nullable: false,
                children: [
                  Arrow.field("key", Type.utf8(), nullable: false),
                  Arrow.field("value", Type.int32(), nullable: true)
                ]
              )
            ]
          )
        ])

      round_trip(schema)
    end
  end

  describe "metadata" do
    test "schema-level metadata round-trips" do
      schema =
        Arrow.schema(
          [
            Arrow.field("x", Type.int32(), nullable: false)
          ],
          metadata: %{"version" => "1", "author" => "test"}
        )

      round_trip(schema)
    end

    test "field-level metadata round-trips" do
      schema =
        Arrow.schema([
          Arrow.field("x", Type.int32(), nullable: false, metadata: %{"unit" => "rows"})
        ])

      round_trip(schema)
    end
  end
end
