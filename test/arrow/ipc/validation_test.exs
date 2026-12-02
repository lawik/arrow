# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.Ipc.ValidationTest do
  @moduledoc """
  Both sides of the IPC codec run `Arrow.validate/2`: the encoders refuse
  to write an inconsistent batch (`ArgumentError`), and the decoders
  refuse to return one (`Arrow.DecodeError`, kind `:malformed`) instead
  of letting it fail later in `Arrow.Logical`.

  The decode cases are hand-built messages: metadata that lies about the
  body in ways our own encoder never would.
  """

  use ExUnit.Case, async: true

  alias Arrow.{Array, Buffer, Logical, Type}
  alias Arrow.Ipc.{Body, Flatbuf, Stream}
  alias Arrow.Ipc.File, as: IpcFile

  defp int64(values) do
    Array.new(Type.int64(), length: length(values), values: Buffer.pack_primitive(values, :int64))
  end

  defp utf8(strings) do
    Array.new(Type.utf8(),
      length: length(strings),
      offsets: Buffer.pack_int32_offsets(Enum.map(strings, &byte_size/1)),
      values: IO.iodata_to_binary(strings)
    )
  end

  # One stream message with the given (unchecked) header and body.
  defp message(header, body \\ <<>>, body_length \\ nil) do
    {:ok, metadata} =
      Flatbuf.encode_message(%{
        version: :V5,
        header: header,
        bodyLength: body_length || byte_size(body)
      })

    pad = rem(8 - rem(byte_size(metadata), 8), 8)

    <<0xFFFFFFFF::little-32, byte_size(metadata) + pad::little-signed-32, metadata::binary,
      0::size(pad)-unit(8), body::binary>>
  end

  defp schema_message(schema) do
    {frame, _size} = Stream.schema_message_frame(schema)
    IO.iodata_to_binary(frame)
  end

  # A stream of `schema` and one record batch message whose metadata is
  # given verbatim.
  defp stream(schema, length, nodes, buffers, body) do
    batch = {:RecordBatch, %{length: length, nodes: nodes, buffers: buffers}}
    schema_message(schema) <> message(batch, body) <> Stream.eos()
  end

  defp fnode(length, null_count \\ 0), do: %{length: length, null_count: null_count}
  defp buffer(offset, length), do: %{offset: offset, length: length}

  # The same batch as a file.
  defp file(schema, length, nodes, buffers, body) do
    schema_frame = schema_message(schema)
    batch_frame = message({:RecordBatch, %{length: length, nodes: nodes, buffers: buffers}}, body)

    block = %{
      offset: 8 + byte_size(schema_frame),
      metaDataLength: byte_size(batch_frame) - byte_size(body),
      bodyLength: byte_size(body)
    }

    footer = Arrow.Ipc.Metadata.encode_footer(schema, [], [block])

    IO.iodata_to_binary([
      "ARROW1\0\0",
      schema_frame,
      batch_frame,
      Stream.eos(),
      footer,
      <<byte_size(footer)::little-32>>,
      "ARROW1"
    ])
  end

  defp unsupported(binary, opts) do
    assert {:error, %Arrow.DecodeError{kind: :unsupported, message: message}} =
             Stream.decode(binary, opts)

    message
  end

  defp malformed(binary, opts \\ []) do
    assert {:error, %Arrow.DecodeError{kind: :malformed, message: message}} =
             Stream.decode(binary, opts)

    message
  end

  @int64 Arrow.schema([Arrow.field("n", Type.int64())])
  @utf8 Arrow.schema([Arrow.field("s", Type.utf8())])

  describe "encoders reject inconsistent batches" do
    test "a column declaring more rows than its values hold" do
      column = Array.new(Type.int64(), length: 1000, values: <<1::little-64>>)
      batch = Arrow.record_batch(@int64, [column])

      for encode <- [&Stream.encode/2, &IpcFile.encode/2, &Stream.encode_to_iodata/2] do
        e = assert_raise(ArgumentError, fn -> encode.(@int64, [batch]) end)
        assert e.message =~ "values buffer is 8 bytes, 1000 slots require 8000"
      end

      assert_raise ArgumentError, ~r/1000 slots require 8000/, fn ->
        Stream.record_batch_message_frame(batch)
      end

      assert_raise ArgumentError, ~r/1000 slots require 8000/, fn -> Body.encode(batch) end
    end

    test "a batch whose length differs from its column's" do
      batch = Arrow.record_batch(@int64, [int64([1, 2])], length: 5)

      assert_raise ArgumentError, ~r/has 2 slots, expected 5/, fn ->
        Stream.encode(@int64, [batch])
      end

      assert_raise ArgumentError, ~r/has 2 slots, expected 5/, fn ->
        IpcFile.encode(@int64, [batch])
      end
    end

    test "a column of another type than its field" do
      batch = Arrow.record_batch(@int64, [utf8(["a", "b"])])

      assert_raise ArgumentError, ~r/array type %{name: :utf8} does not match field type/, fn ->
        Stream.encode(@int64, [batch])
      end

      assert_raise ArgumentError, ~r/does not match field type/, fn ->
        IpcFile.encode(@int64, [batch])
      end
    end

    test "a batch with another schema than the stream's" do
      batch = Arrow.record_batch(@utf8, [utf8(["a"])])

      assert_raise ArgumentError, ~r/different schema/, fn -> Stream.encode(@int64, [batch]) end
      assert_raise ArgumentError, ~r/different schema/, fn -> IpcFile.encode(@int64, [batch]) end
    end

    test "a dictionary whose values are not of the field's type" do
      schema =
        Arrow.schema([
          Arrow.field("d", Type.utf8(), dictionary: Arrow.dictionary_encoding(0, Type.int8()))
        ])

      assert_raise ArgumentError, ~r/does not match field type %{name: :utf8}/, fn ->
        Stream.encode(schema, [], %{0 => int64([1])})
      end

      assert_raise ArgumentError, ~r/does not match field type/, fn ->
        IpcFile.encode(schema, [], %{0 => int64([1])})
      end

      assert_raise ArgumentError, ~r/no referencing field/, fn ->
        Stream.dictionary_batch_message_frame(9, utf8(["a"]), schema)
      end

      # Without a schema the values are only checked against themselves.
      assert {_frame, _, _} = Stream.dictionary_batch_message_frame(9, utf8(["a"]))

      assert_raise ArgumentError, ~r/offsets buffer is 0 bytes/, fn ->
        Stream.dictionary_batch_message_frame(9, %{utf8(["a"]) | offsets: <<>>})
      end
    end

    test "what the encoders accept, their decoders accept" do
      {validity, 1} = Buffer.pack_validity([1, 0, 1])
      padded = %{int64([1, 2, 3]) | null_count: 1, validity: validity <> <<0::56>>}
      batch = Arrow.record_batch(@int64, [padded])

      assert {:ok, %{batches: [decoded]}} = Stream.decode(Stream.encode(@int64, [batch]))
      assert Logical.to_list(hd(decoded.columns)) == [1, nil, 3]
      assert {:ok, %{batches: [^decoded]}} = IpcFile.decode(IpcFile.encode(@int64, [batch]))
    end
  end

  describe "decoders reject metadata that lies about the body" do
    test "a node claiming more rows than the values buffer holds" do
      binary = stream(@int64, 1000, [fnode(1000)], [buffer(0, 0), buffer(0, 8)], <<1::little-64>>)

      assert malformed(binary) =~
               ~s|column 0 ("n"): values buffer is 8 bytes, 1000 slots require 8000|
    end

    test "a batch length that differs from the column's node" do
      body = <<1::little-64, 2::little-64>>
      binary = stream(@int64, 5, [fnode(2)], [buffer(0, 0), buffer(0, 16)], body)
      assert malformed(binary) =~ "has 2 slots, expected 5"
    end

    test "offsets that end beyond the values" do
      body = <<0::little-32, 900::little-32, 5::little-32, 0::32, "ab", 0::48>>
      binary = stream(@utf8, 2, [fnode(2)], [buffer(0, 0), buffer(0, 12), buffer(16, 2)], body)
      assert malformed(binary) =~ "last offset 5 is beyond the 2 values bytes"
    end

    test "offsets that go backwards are caught by validate: :full" do
      body = <<0::little-32, 2::little-32, 1::little-32, 2::little-32, "ab", 0::48>>
      binary = stream(@utf8, 3, [fnode(3)], [buffer(0, 0), buffer(0, 16), buffer(16, 2)], body)

      assert {:ok, %{batches: [_]}} = Stream.decode(binary)
      assert malformed(binary, validate: :full) =~ "offsets are not monotonically non-decreasing"
    end

    test "values that are not UTF-8 are caught by validate: :full" do
      body = <<0::little-32, 1::little-32, 2::little-32, 0::32, "a", 0xFF, 0::48>>
      binary = stream(@utf8, 2, [fnode(2)], [buffer(0, 0), buffer(0, 12), buffer(16, 2)], body)

      assert {:ok, %{batches: [%{columns: [column]}]}} = Stream.decode(binary)
      assert Array.to_list(column) == ["a", <<0xFF>>]

      assert malformed(binary, validate: :full) ==
               ~s|column 0 ("s"): the value at slot 1 is not valid UTF-8|

      file = file(@utf8, 2, [fnode(2)], [buffer(0, 0), buffer(0, 12), buffer(16, 2)], body)
      assert {:ok, _} = IpcFile.decode(file)

      assert {:error, %Arrow.DecodeError{kind: :malformed, message: message}} =
               IpcFile.decode(file, validate: :full)

      assert message =~ "slot 1 is not valid UTF-8"

      # Under a null slot the bytes do not matter.
      body = <<0b01, 0::56, 0::little-32, 1::little-32, 2::little-32, 0::32, "a", 0xFF, 0::48>>

      binary =
        stream(@utf8, 2, [fnode(2, 1)], [buffer(0, 1), buffer(8, 12), buffer(24, 2)], body)

      assert {:ok, %{batches: [%{columns: [column]}]}} = Stream.decode(binary, validate: :full)
      assert Array.to_list(column) == ["a", nil]
    end

    test "the values of a dictionary that are not UTF-8 are caught by validate: :full" do
      field = Arrow.field("d", Type.utf8(), dictionary: Arrow.dictionary_encoding(0, Type.int8()))
      schema = Arrow.schema([field])
      body = <<0::little-32, 1::little-32, 2::little-32, 0::32, "a", 0xFF, 0::48>>

      dictionary =
        {:DictionaryBatch,
         %{
           id: 0,
           isDelta: false,
           data: %{
             length: 2,
             nodes: [fnode(2)],
             buffers: [buffer(0, 0), buffer(0, 12), buffer(16, 2)]
           }
         }}

      binary = schema_message(schema) <> message(dictionary, body) <> Stream.eos()
      assert {:ok, %{dictionaries: %{0 => _}}} = Stream.decode(binary)
      assert malformed(binary, validate: :full) == "the value at slot 1 is not valid UTF-8"
    end

    test "a buffer with a negative length or offset" do
      body = <<1::little-64, 2::little-64>>

      for values <- [buffer(8, -8), buffer(-8, 8), buffer(16, -16)] do
        binary = stream(@int64, 1, [fnode(1)], [buffer(0, 0), values], body)
        assert malformed(binary) =~ "lies outside the 16-byte body"
      end
    end

    test "a buffer that extends beyond the body" do
      binary = stream(@int64, 2, [fnode(2)], [buffer(0, 0), buffer(8, 16)], <<0::128>>)
      assert malformed(binary) =~ "(offset 8, length 16) lies outside the 16-byte body"
    end

    test "a negative validity buffer when there are nulls" do
      binary = stream(@int64, 1, [fnode(1, 1)], [buffer(8, -8), buffer(0, 8)], <<0::64>>)
      assert malformed(binary) =~ "lies outside"
    end

    test "a null_count outside 0..length" do
      body = <<0xFF, 0::56, 1::little-64>>

      for null_count <- [2, -1] do
        binary = stream(@int64, 1, [fnode(1, null_count)], [buffer(0, 1), buffer(8, 8)], body)
        assert malformed(binary) =~ "null_count #{null_count} is outside 0..1"
      end
    end

    test "a negative node or batch length" do
      binary = stream(@int64, -1, [fnode(-1)], [buffer(0, 0), buffer(0, 0)], <<>>)
      assert malformed(binary) =~ "non-negative integer"
    end

    test "a struct child shorter than the struct" do
      schema =
        Arrow.schema([
          Arrow.field("st", Type.struct(), children: [Arrow.field("a", Type.int64())])
        ])

      nodes = [fnode(3), fnode(1)]
      buffers = [buffer(0, 0), buffer(0, 0), buffer(0, 8)]

      assert malformed(stream(schema, 3, nodes, buffers, <<0::64>>)) =~
               ~s|child 0 ("a"): has 1 slots|
    end

    test "a fixed-size list child of the wrong length" do
      schema =
        Arrow.schema([
          Arrow.field("f", Type.fixed_size_list(2), children: [Arrow.field("item", Type.int64())])
        ])

      nodes = [fnode(2), fnode(3)]
      buffers = [buffer(0, 0), buffer(0, 0), buffer(0, 24)]
      assert malformed(stream(schema, 2, nodes, buffers, <<0::192>>)) =~ "has 3 slots, expected 4"
    end

    test "a dictionary index out of bounds is caught by validate: :full" do
      schema =
        Arrow.schema([
          Arrow.field("d", Type.utf8(), dictionary: Arrow.dictionary_encoding(0, Type.int8()))
        ])

      {dictionary, _, _} = Stream.dictionary_batch_message_frame(0, utf8(["a", "b"]), schema)

      batch =
        {:RecordBatch, %{length: 2, nodes: [fnode(2)], buffers: [buffer(0, 0), buffer(0, 2)]}}

      binary =
        IO.iodata_to_binary([
          schema_message(schema),
          dictionary,
          message(batch, <<1, 7, 0::48>>),
          Stream.eos()
        ])

      assert {:ok, %{batches: [_]}} = Stream.decode(binary)
      assert malformed(binary, validate: :full) =~ "dictionary index 7 at slot 1 is out of bounds"
    end

    test "a dictionary batch whose declared length differs from its array" do
      schema =
        Arrow.schema([
          Arrow.field("d", Type.int64(), dictionary: Arrow.dictionary_encoding(0, Type.int8()))
        ])

      data = %{length: 5, nodes: [fnode(1)], buffers: [buffer(0, 0), buffer(0, 8)]}
      dictionary = message({:DictionaryBatch, %{id: 0, data: data, isDelta: false}}, <<0::64>>)

      assert malformed(schema_message(schema) <> dictionary) =~
               "declares 5 values but its array has 1"
    end

    test "a zero-row variable-size column may omit its offsets" do
      binary = stream(@utf8, 0, [fnode(0)], [buffer(0, 0), buffer(0, 0), buffer(0, 0)], <<>>)

      assert {:ok, %{batches: [%{columns: [column]}]}} = Stream.decode(binary, validate: :full)
      assert column.offsets == <<0::32>>
      assert Logical.to_list(column) == []
    end
  end

  describe "errors name the real problem" do
    test "too few field nodes" do
      binary = stream(@int64, 1, [], [buffer(0, 0), buffer(0, 8)], <<0::64>>)
      message = malformed(binary)

      assert message =~ ~s|too few field nodes: none is left for field "n"|
      refute message =~ "unsupported"
    end

    test "too few buffers" do
      binary = stream(@int64, 1, [fnode(1)], [buffer(0, 0)], <<0::64>>)
      message = malformed(binary)

      assert message =~ ~s|too few buffers: field "n"|
      assert message =~ "needs 2"
      refute message =~ "unsupported"
    end

    test "descriptors left over" do
      buffers = [buffer(0, 0), buffer(0, 8), buffer(0, 8)]
      binary = stream(@int64, 1, [fnode(1), fnode(1)], buffers, <<0::64>>)

      assert malformed(binary) =~ "1 field nodes and 1 buffers are left over"
    end

    test "a list field without its child field" do
      schema = Arrow.schema([Arrow.field("l", Type.list())])
      buffers = [buffer(0, 0), buffer(0, 4)]

      assert malformed(stream(schema, 0, [fnode(0)], buffers, <<0::64>>)) =~
               "must have exactly one child field, it has 0"
    end

    test "an integer of a bit width no layout exists for is unsupported, not malformed" do
      fb_schema = %{
        endianness: :Little,
        fields: [
          %{
            name: "odd",
            nullable: true,
            type: {:Int, %{bitWidth: 24, is_signed: true}},
            children: [],
            custom_metadata: nil
          }
        ],
        custom_metadata: nil,
        features: []
      }

      batch =
        {:RecordBatch, %{length: 1, nodes: [fnode(1)], buffers: [buffer(0, 0), buffer(0, 3)]}}

      binary = message({:Schema, fb_schema}) <> message(batch, <<0::64>>) <> Stream.eos()

      assert {:error, %Arrow.DecodeError{kind: :unsupported, message: message}} =
               Stream.decode(binary)

      assert message =~ "bit_width: 24"
      assert message =~ ~s|field "odd"|
    end

    test "a dictionary index type of a bit width no layout exists for is unsupported" do
      field = %{
        name: "d",
        type: Type.utf8(),
        nullable: true,
        children: [],
        metadata: %{},
        dictionary: %{
          id: 0,
          index_type: %{name: :int, bit_width: 12, signed: true},
          is_ordered: false
        }
      }

      e =
        assert_raise(Arrow.DecodeError, fn ->
          Body.decode(
            %{fields: [field], metadata: %{}},
            0,
            [fnode(0)],
            [buffer(0, 0), buffer(0, 0)],
            <<>>
          )
        end)

      assert e.kind == :unsupported
      assert e.message =~ "dictionary index type"
    end
  end

  describe "lengths the body cannot bound" do
    test "a null column claiming 2^62 rows is refused by the default :max_rows" do
      rows = Integer.pow(2, 62)
      schema = Arrow.schema([Arrow.field("n", Type.null())])
      binary = stream(schema, rows, [fnode(rows, rows)], [], <<>>)

      for result <- [
            Stream.decode(binary),
            Stream.decode(binary, max_rows: rows - 1),
            IpcFile.decode(file(schema, rows, [fnode(rows, rows)], [], <<>>))
          ] do
        assert {:error, %Arrow.DecodeError{kind: :unsupported, message: message}} = result
        assert message =~ ":max_rows"
      end

      # At the limit exactly it is accepted.
      assert {:ok, _} = Stream.decode(binary, max_rows: rows)
    end

    test ":max_rows applies to nested arrays and to dictionaries" do
      # A list column of one row whose null child claims a million.
      schema =
        Arrow.schema([
          Arrow.field("l", Type.large_list(), children: [Arrow.field("item", Type.null())])
        ])

      body = <<0::little-64, 1_000_000::little-64>>
      nodes = [fnode(1), fnode(1_000_000, 1_000_000)]
      binary = stream(schema, 1, nodes, [buffer(0, 0), buffer(0, 16)], body)

      assert {:ok, %{batches: [%{length: 1}]}} = Stream.decode(binary)
      assert {:ok, _} = Stream.decode(binary, max_rows: 1_000_000)
      assert unsupported(binary, max_rows: 999_999) =~ "1000000 rows exceeds"

      {:ok, [_schema, _batch | _], _} = Stream.feed(Stream.decoder(max_rows: 1_000_000), binary)

      # The schema event is delivered first, the error by the next call.
      {:ok, [{:schema, _}], decoder} = Stream.feed(Stream.decoder(max_rows: 10), binary)
      assert {:error, %Arrow.DecodeError{kind: :unsupported}} = Stream.finish(decoder)

      assert_raise ArgumentError, ~r/:max_rows/, fn -> Stream.decoder(max_rows: 0) end
      assert_raise ArgumentError, ~r/:max_rows/, fn -> IpcFile.reader(<<>>, max_rows: -1) end
    end

    test "with the limit lifted, a null column of 2^62 rows costs nothing to decode or to probe" do
      rows = Integer.pow(2, 62)
      schema = Arrow.schema([Arrow.field("n", Type.null())])
      binary = stream(schema, rows, [fnode(rows, rows)], [], <<>>)

      {:memory, before} = Process.info(self(), :memory)

      assert {:ok, %{batches: [%{length: ^rows, columns: [column]}]}} =
               Stream.decode(binary, max_rows: :infinity)

      assert column == %{type: Type.null(), length: rows, null_count: rows}

      # Everything that does not walk all the rows works...
      assert Arrow.Array.at(column, rows - 1) == nil

      assert column |> Arrow.Array.slice(rows - 5, 5) |> Arrow.Array.to_list() == [
               nil,
               nil,
               nil,
               nil,
               nil
             ]

      assert column |> Arrow.Array.stream() |> Enum.take(3) == [nil, nil, nil]
      assert Arrow.Array.copy(column) == column

      assert Enum.reduce_while(Arrow.Array.stream(column), 0, fn nil, n ->
               if n == 5000, do: {:halt, n}, else: {:cont, n + 1}
             end) == 5000

      # ... and the one thing that would is refused rather than attempted.
      assert_raise ArgumentError, ~r/no buffer stands behind/, fn ->
        Arrow.Array.to_list(column)
      end

      {:memory, later} = Process.info(self(), :memory)
      assert later - before < 1_000_000
    end

    test "to_list/2 refuses long arrays without buffers wherever they are nested" do
      big = Arrow.Array.null(1_048_577)
      assert length(Arrow.Array.to_list(Arrow.Array.null(1_048_576))) == 1_048_576
      assert_raise ArgumentError, ~r/reduce\/4 or stream\/2/, fn -> Arrow.Array.to_list(big) end

      list =
        Arrow.Array.new(Type.large_list(),
          length: 1,
          offsets: <<0::little-64, 1_048_577::little-64>>,
          values: big
        )

      assert_raise ArgumentError, fn -> Arrow.Array.to_list(list) end
      assert_raise ArgumentError, fn -> Arrow.Array.at(list, 0) end

      empty_struct = Arrow.Array.new(Type.struct(), length: 1_048_577, children: [])
      assert_raise ArgumentError, fn -> Arrow.Array.to_list(empty_struct) end
      assert Arrow.Array.at(empty_struct, 7) == []

      assert Arrow.Array.reduce(Arrow.Array.slice(empty_struct, 0, 3000), 0, fn [], n -> n + 1 end) ==
               3000
    end

    test "with the limit lifted, any other column claiming 2^62 rows is rejected by its buffers" do
      rows = Integer.pow(2, 62)

      for {type, buffers} <- [
            {Type.int64(), 2},
            {Type.bool(), 2},
            {Type.utf8(), 3},
            {Type.fixed_size_binary(1), 2}
          ] do
        schema = Arrow.schema([Arrow.field("x", type)])
        descs = List.duplicate(buffer(0, 8), buffers)
        binary = stream(schema, rows, [fnode(rows)], descs, <<0::64>>)
        assert malformed(binary, max_rows: :infinity) =~ "slots require"
      end
    end

    test "a message claiming a 2^60-byte body is only truncated input" do
      batch =
        {:RecordBatch, %{length: 0, nodes: [fnode(0)], buffers: [buffer(0, 0), buffer(0, 0)]}}

      binary = schema_message(@int64) <> message(batch, <<>>, Integer.pow(2, 60))

      assert malformed(binary) =~ "truncated stream"
    end
  end

  describe "the same checks through the file reader" do
    test "a file whose batch metadata lies is rejected" do
      # A file is the stream's frames between magic and footer; build one
      # around a lying record batch message by hand.
      batch =
        {:RecordBatch,
         %{length: 1000, nodes: [fnode(1000)], buffers: [buffer(0, 0), buffer(0, 8)]}}

      schema_frame = schema_message(@int64)
      batch_frame = message(batch, <<1::little-64>>)

      block = %{
        offset: 8 + byte_size(schema_frame),
        metaDataLength: byte_size(batch_frame) - 8,
        bodyLength: 8
      }

      footer = Arrow.Ipc.Metadata.encode_footer(@int64, [], [block])

      file =
        IO.iodata_to_binary([
          "ARROW1\0\0",
          schema_frame,
          batch_frame,
          Stream.eos(),
          footer,
          <<byte_size(footer)::little-32>>,
          "ARROW1"
        ])

      assert {:error, %Arrow.DecodeError{kind: :malformed, message: message}} =
               IpcFile.decode(file)

      assert message =~ "values buffer is 8 bytes, 1000 slots require 8000"

      assert {:ok, reader} = IpcFile.reader(file)
      assert {:ok, 1000} = IpcFile.batch_length(reader, 0)
      assert {:error, %Arrow.DecodeError{kind: :malformed}} = IpcFile.read_batch(reader, 0)
    end
  end
end
