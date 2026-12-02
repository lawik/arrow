# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.Ipc.HardeningTest do
  @moduledoc """
  Regression tests for correctness hardening in the IPC layer:
  compressed bodies, big-endian and Float16 schema rejection,
  encode-side dictionary registry validation, push_buffer length
  invariants, validity/node consistency, duplicate Schema messages, and
  file Block continuation-marker verification.
  """

  use ExUnit.Case, async: true

  alias Arrow.{Array, Buffer, Type}
  alias Arrow.Ipc.{Body, Metadata}

  @golden Path.expand("../../golden", __DIR__)

  ## ---------------------------------------------------------------------
  ## Compressed bodies (pyarrow LZ4 golden fixtures)
  ## ---------------------------------------------------------------------

  describe "compressed record batch bodies" do
    # Rejected as unsupported before 0.2.0; decompressed since (see
    # compression_test.exs for the full coverage).
    for {name, mod} <- [
          {"compressed.stream", Arrow.Ipc.Stream},
          {"compressed.arrow", Arrow.Ipc.File}
        ] do
      test "LZ4-compressed #{name} is decoded" do
        bin = File.read!(Path.join(@golden, unquote(name)))
        assert {:ok, %{batches: [batch]}} = unquote(mod).decode(bin, validate: :full)

        assert Enum.map(batch.columns, &Array.to_list/1) == [
                 [1, 2, nil, 4, 5],
                 ["aaaa", "bbbb", nil, "cccc", "dddd"]
               ]
      end
    end

    test "a codec the format does not define is rejected as unsupported" do
      bin = File.read!(Path.join(@golden, "compressed.stream"))

      {:ok, [_schema, {:record_batch, _, _} | _], _} =
        Arrow.Ipc.Stream.feed(Arrow.Ipc.Stream.decoder(), bin)

      e =
        assert_raise(Arrow.DecodeError, fn ->
          Arrow.Ipc.Compression.decompress_body(%{codec: nil, method: :BUFFER}, [], <<>>)
        end)

      assert e.kind == :unsupported
    end
  end

  ## ---------------------------------------------------------------------
  ## Schema-level rejections (metadata layer)
  ## ---------------------------------------------------------------------

  describe "schema decoding rejections" do
    test "big-endian schema raises an unsupported Arrow.DecodeError" do
      fb = %{endianness: :Big, fields: [], custom_metadata: [], features: []}

      e = assert_raise(Arrow.DecodeError, fn -> Metadata.schema_from_fb(fb) end)
      assert e.kind == :unsupported
      assert e.message =~ "big-endian"
    end

    test "Float16 (HALF precision) field raises an unsupported Arrow.DecodeError" do
      fb_field = %{
        name: "h",
        nullable: true,
        type: {:FloatingPoint, %{precision: :HALF}},
        dictionary: nil,
        children: [],
        custom_metadata: []
      }

      fb = %{
        endianness: :Little,
        fields: [fb_field],
        custom_metadata: [],
        features: []
      }

      e = assert_raise(Arrow.DecodeError, fn -> Metadata.schema_from_fb(fb) end)
      assert e.kind == :unsupported
      assert e.message =~ "HALF"
    end
  end

  ## ---------------------------------------------------------------------
  ## Encode-side dictionary registry validation
  ## ---------------------------------------------------------------------

  describe "dictionary-encoded field without registry entry" do
    defp dict_schema do
      Arrow.schema([
        Arrow.field("d", Type.utf8(),
          nullable: true,
          dictionary: Arrow.dictionary_encoding(7, Type.int8())
        )
      ])
    end

    test "Stream.encode raises when the registry is missing the id" do
      e =
        assert_raise(ArgumentError, fn -> Arrow.Ipc.Stream.encode(dict_schema(), [], %{}) end)

      assert e.message =~ "id 7"
      refute e.message =~ "unsupported"
    end

    test "File.encode raises when the registry is missing the id" do
      assert_raise ArgumentError, ~r/id 7/, fn ->
        Arrow.Ipc.File.encode(dict_schema(), [], %{})
      end
    end

    test "a populated registry still encodes and round-trips" do
      values = utf8(["a", "b"])
      bin = Arrow.Ipc.Stream.encode(dict_schema(), [], %{7 => values})

      assert {:ok, %{dictionaries: %{7 => %{type: %{name: :utf8}, length: 2}}}} =
               Arrow.Ipc.Stream.decode(bin)
    end
  end

  ## ---------------------------------------------------------------------
  ## push_buffer length invariant
  ## ---------------------------------------------------------------------

  describe "buffer length invariant on encode" do
    test "undersized buffer raises (no silent body desync)" do
      # 9 rows need a 2-byte validity bitmap; hand it 1 byte.
      arr =
        Array.new(Type.int32(),
          length: 9,
          null_count: 1,
          validity: <<0xFF>>,
          values: <<0::size(9 * 32)>>
        )

      e = assert_raise(ArgumentError, fn -> Body.encode_array(arr) end)
      assert e.message =~ "validity bitmap is 1 bytes, 9 slots require 2"
      refute e.message =~ "unsupported"
    end

    test "oversized (padded) buffer is truncated and the output decodes correctly" do
      # A validity bitmap carrying its 8-byte alignment padding, as kept
      # when re-encoding buffers sliced out of a foreign IPC body. Only
      # 1 byte is meaningful for 5 rows; the descriptor must say 1, and
      # the following column must not be shifted by the extra 7 bytes.
      {validity, 1} = Buffer.pack_validity([1, 0, 1, 1, 1])
      padded_validity = validity <> <<0::size(7 * 8)>>

      ints =
        Array.new(Type.int32(),
          length: 5,
          null_count: 1,
          validity: padded_validity,
          values: Buffer.pack_primitive([1, 0, 3, 4, 5], :int32)
        )

      strings = utf8(["a", "bb", "ccc", "dddd", "eeeee"])

      schema =
        Arrow.schema([
          Arrow.field("i", Type.int32()),
          Arrow.field("s", Type.utf8(), nullable: false)
        ])

      batch = Arrow.record_batch(schema, [ints, strings], length: 5)

      assert {:ok, %{batches: [decoded]}} =
               schema |> Arrow.Ipc.Stream.encode([batch]) |> Arrow.Ipc.Stream.decode()

      assert [
               %{type: %{name: :int, bit_width: 32, signed: true}} = dec_ints,
               %{type: %{name: :utf8}} = dec_strings
             ] = decoded.columns

      assert Buffer.unpack_validity(dec_ints.validity, 5) == [1, 0, 1, 1, 1]
      assert dec_ints.values == ints.values
      assert dec_strings.offsets == strings.offsets
      assert dec_strings.values == strings.values
    end
  end

  ## ---------------------------------------------------------------------
  ## Validity / node consistency on decode
  ## ---------------------------------------------------------------------

  describe "zero-length buffers vs. node claims" do
    test "zero-length validity with null_count > 0 raises instead of fabricating a bitmap" do
      schema = Arrow.schema([Arrow.field("i", Type.int32())])

      nodes = [%{length: 4, null_count: 2}]
      buffers = [%{offset: 0, length: 0}, %{offset: 0, length: 16}]

      e =
        assert_raise(Arrow.DecodeError, fn ->
          Body.decode(schema, 4, nodes, buffers, <<0::size(16 * 8)>>)
        end)

      assert e.kind == :malformed
      assert e.message =~ "zero declared length"
    end

    test "zero-length Bool values buffer with rows raises" do
      schema = Arrow.schema([Arrow.field("b", Type.bool())])
      nodes = [%{length: 3, null_count: 0}]
      buffers = [%{offset: 0, length: 0}, %{offset: 0, length: 0}]

      e = assert_raise(Arrow.DecodeError, fn -> Body.decode(schema, 3, nodes, buffers, <<>>) end)
      assert e.kind == :malformed
      assert e.message =~ "values buffer is 0 bytes, 3 slots require 1"
    end

    test "legitimate paths survive: omitted validity and zero-row Bool" do
      schema = Arrow.schema([Arrow.field("b", Type.bool())])

      # null_count == 0 with a zero-length validity buffer decodes to nil.
      nodes = [%{length: 3, null_count: 0}]
      buffers = [%{offset: 0, length: 0}, %{offset: 0, length: 8}]
      batch = Body.decode(schema, 3, nodes, buffers, <<0b101, 0::size(7 * 8)>>)
      assert [%{type: %{name: :bool}, length: 3, validity: nil}] = batch.columns

      # A zero-row batch needs no bytes at all.
      nodes = [%{length: 0, null_count: 0}]
      buffers = [%{offset: 0, length: 0}, %{offset: 0, length: 0}]
      batch = Body.decode(schema, 0, nodes, buffers, <<>>)
      assert [%{type: %{name: :bool}, length: 0, validity: nil, values: <<>>}] = batch.columns
    end
  end

  ## ---------------------------------------------------------------------
  ## Stream / file framing
  ## ---------------------------------------------------------------------

  describe "framing hardening" do
    test "a duplicate Schema message mid-stream is an error" do
      schema = Arrow.schema([Arrow.field("i", Type.int32())])

      bin = Arrow.Ipc.Stream.encode(schema, [])
      schema_frame = binary_part(bin, 0, byte_size(bin) - byte_size(Arrow.Ipc.Stream.eos()))
      doubled = schema_frame <> schema_frame <> Arrow.Ipc.Stream.eos()

      assert {:error, %Arrow.DecodeError{kind: :malformed, message: msg}} =
               Arrow.Ipc.Stream.decode(doubled)

      assert msg =~ "duplicate Schema"
    end

    test "a file Block offset that misses the continuation marker is an error" do
      schema = Arrow.schema([Arrow.field("i", Type.int32())])

      ints =
        Array.new(Type.int32(),
          length: 3,
          null_count: 0,
          validity: nil,
          values: Buffer.pack_primitive([1, 2, 3], :int32)
        )

      batch = Arrow.record_batch(schema, [ints], length: 3)
      file_bin = Arrow.Ipc.File.encode(schema, [batch])

      # The batch Block points just past magic + schema frame; zero out
      # its continuation marker to simulate a corrupt offset. (What is
      # there now reads as legacy framing with a metadata length of
      # zero, which is not a message either.)
      {_frame, schema_meta_len} = Arrow.Ipc.Stream.schema_message_frame(schema)
      block_offset = 8 + schema_meta_len

      <<pre::binary-size(^block_offset), _marker::binary-size(4), rest::binary>> = file_bin
      corrupt = pre <> <<0, 0, 0, 0>> <> rest

      assert {:ok, _} = Arrow.Ipc.File.decode(file_bin)

      assert {:error, %Arrow.DecodeError{kind: :malformed, message: msg}} =
               Arrow.Ipc.File.decode(corrupt)

      assert msg =~ "does not point at a message"
    end
  end

  ## ---------------------------------------------------------------------
  ## Helpers
  ## ---------------------------------------------------------------------

  defp utf8(strings) do
    Array.new(Type.utf8(),
      length: length(strings),
      null_count: 0,
      validity: nil,
      offsets: Buffer.pack_int32_offsets(Enum.map(strings, &byte_size/1)),
      values: IO.iodata_to_binary(strings)
    )
  end
end
