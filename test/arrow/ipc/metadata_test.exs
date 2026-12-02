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

    test "metadata values are bytes; they need not be UTF-8" do
      schema =
        Arrow.schema(
          [
            Arrow.field("x", Type.int32(),
              metadata: %{"ARROW:extension:metadata" => <<0, 255, 1>>}
            )
          ],
          metadata: %{"blob" => <<0xFF, 0xFE>>}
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

  describe "strings that are not UTF-8" do
    @bad <<"caf", 0xE9>>

    # A schema message with `good` replaced by bytes of the same length.
    defp schema_with(schema, good) do
      binary = Metadata.encode_message({:Schema, Metadata.schema_to_fb(schema)}, 0)
      assert [_] = :binary.matches(binary, good)
      forged = :binary.replace(binary, good, @bad)
      assert %{header: {:Schema, fb_schema}} = Metadata.decode_message(forged)
      fb_schema
    end

    test "a field name, a metadata key or a timezone is malformed on decode" do
      child = Arrow.field("item", Type.timestamp(:second, "UTC!"), metadata: %{"kkey" => "v"})

      schema =
        Arrow.schema([Arrow.field("name", Type.list(), children: [child])],
          metadata: %{"skey" => "value"}
        )

      for {good, what} <- [
            {"name", "field name"},
            {"item", "field name"},
            {"kkey", "metadata key"},
            {"skey", "metadata key"},
            {"UTC!", "timezone"}
          ] do
        error =
          assert_raise Arrow.DecodeError, fn ->
            Metadata.schema_from_fb(schema_with(schema, good))
          end

        assert error.kind == :malformed
        assert error.message =~ "a #{what} of the schema is not valid UTF-8"
      end

      # A metadata value is bytes.
      schema = Arrow.schema([Arrow.field("x", Type.int32())], metadata: %{"k" => "data"})

      assert %{metadata: %{"k" => @bad}} =
               Metadata.schema_from_fb(schema_with(schema, "data"))
    end

    test "the decoders return the error" do
      schema = Arrow.schema([Arrow.field("name", Type.int32())])
      stream = Arrow.Ipc.Stream.encode(schema, [])
      forged = :binary.replace(stream, "name", @bad)

      assert {:error, %Arrow.DecodeError{kind: :malformed, message: message}} =
               Arrow.Ipc.Stream.decode(forged)

      assert message =~ "field name"

      # In a file, the footer's schema is the one that is read.
      file = Arrow.Ipc.File.encode(schema, [])
      assert [_inline, _footer] = :binary.matches(file, "name")
      forged = :binary.replace(file, "name", @bad, [:global])
      assert {:error, %Arrow.DecodeError{kind: :malformed}} = Arrow.Ipc.File.decode(forged)
      assert {:error, %Arrow.DecodeError{kind: :malformed}} = Arrow.Ipc.File.reader(forged)
    end

    test "the encoders refuse to write them" do
      for schema <- [
            Arrow.schema([Arrow.field(@bad, Type.int32())]),
            Arrow.schema([Arrow.field("x", Type.int32(), metadata: %{@bad => "v"})]),
            Arrow.schema([Arrow.field("x", Type.int32())], metadata: %{@bad => "v"}),
            Arrow.schema([Arrow.field("x", Type.timestamp(:second, @bad))])
          ] do
        for encode <- [&Arrow.Ipc.Stream.encode/2, &Arrow.Ipc.File.encode/2] do
          assert_raise ArgumentError, ~r/is not valid UTF-8/, fn -> encode.(schema, []) end
        end
      end
    end
  end
end
