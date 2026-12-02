# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.Ipc.IncrementalTest do
  @moduledoc """
  The APIs that work on less than a whole stream or file: the incremental
  stream decoder (including dictionary replacement and legacy framing),
  the random-access file reader, the incremental file writer, and the
  iodata encoders.
  """

  use ExUnit.Case, async: true

  alias Arrow.{Array, Buffer, Logical, Type}
  alias Arrow.Ipc.{Flatbuf, Stream}
  alias Arrow.Ipc.File, as: IpcFile

  ## ---------------------------------------------------------------------
  ## Fixtures
  ## ---------------------------------------------------------------------

  defp utf8(strings) do
    Array.new(Type.utf8(),
      length: length(strings),
      offsets: Buffer.pack_int32_offsets(Enum.map(strings, &byte_size/1)),
      values: IO.iodata_to_binary(strings)
    )
  end

  defp int64(values) do
    Array.new(Type.int64(), length: length(values), values: Buffer.pack_primitive(values, :int64))
  end

  defp int8(values) do
    Array.new(Type.int8(), length: length(values), values: Buffer.pack_primitive(values, :int8))
  end

  defp plain_schema do
    Arrow.schema([Arrow.field("n", Type.int64()), Arrow.field("s", Type.utf8())])
  end

  defp plain_batch(numbers) do
    Arrow.record_batch(plain_schema(), [int64(numbers), utf8(Enum.map(numbers, &"row #{&1}"))])
  end

  defp plain_batches, do: [plain_batch([1, 2, 3]), plain_batch([]), plain_batch([4, 5])]

  defp dict_schema do
    Arrow.schema([
      Arrow.field("d", Type.utf8(), dictionary: Arrow.dictionary_encoding(0, Type.int8()))
    ])
  end

  defp dict_batch(indices) do
    Arrow.record_batch(dict_schema(), [Array.dictionary(0, int8(indices))])
  end

  defp frame({iodata, _meta_len}), do: IO.iodata_to_binary(iodata)
  defp frame({iodata, _meta_len, _body_len}), do: IO.iodata_to_binary(iodata)

  # schema, dict0=[a,b], batch(0,1), dict0=[X,Y], batch(0,1)
  defp replacement_stream do
    IO.iodata_to_binary([
      frame(Stream.schema_message_frame(dict_schema())),
      frame(Stream.dictionary_batch_message_frame(0, utf8(["a", "b"]), dict_schema())),
      frame(Stream.record_batch_message_frame(dict_batch([0, 1]))),
      frame(Stream.dictionary_batch_message_frame(0, utf8(["X", "Y"]), dict_schema())),
      frame(Stream.record_batch_message_frame(dict_batch([0, 1]))),
      Stream.eos()
    ])
  end

  # Feeds `binary` in chunks of the given sizes (cycled) and returns every
  # event, having checked the stream finishes cleanly.
  defp feed_in_chunks(binary, sizes, decoder \\ Stream.decoder()) do
    {events, decoder} = feed_chunks(binary, sizes, decoder, [])
    assert :ok = Stream.finish(decoder)
    events
  end

  defp feed_chunks(<<>>, _sizes, decoder, events), do: {events, decoder}

  defp feed_chunks(binary, [size | sizes], decoder, events) do
    size = min(size, byte_size(binary))
    <<chunk::binary-size(^size), rest::binary>> = binary
    assert {:ok, new, decoder} = Stream.feed(decoder, chunk)
    feed_chunks(rest, sizes ++ [size], decoder, events ++ new)
  end

  defp resolve(events) do
    for {:record_batch, batch, dictionaries} <- events do
      Logical.to_list(hd(batch.columns), dictionaries)
    end
  end

  ## ---------------------------------------------------------------------
  ## Incremental stream decoding
  ## ---------------------------------------------------------------------

  describe "Stream.decoder/1, feed/2, finish/1" do
    test "yields schema, batches and end-of-stream in order" do
      binary = Stream.encode(plain_schema(), plain_batches())
      [b1, b2, b3] = plain_batches()

      assert {:ok, events, decoder} = Stream.feed(Stream.decoder(), binary)

      assert events == [
               {:schema, plain_schema()},
               {:record_batch, b1, %{}},
               {:record_batch, b2, %{}},
               {:record_batch, b3, %{}},
               :end_of_stream
             ]

      assert decoder.schema == plain_schema()
      assert :ok = Stream.finish(decoder)
    end

    test "any chunking yields the same events" do
      binary = Stream.encode(plain_schema(), plain_batches())
      expected = feed_in_chunks(binary, [byte_size(binary)])

      for sizes <- [[1], [2], [3], [7], [8], [64], [1, 250, 3], [5, 1, 1, 90]] do
        assert feed_in_chunks(binary, sizes) == expected, "chunk sizes #{inspect(sizes)}"
      end
    end

    test "a chunk that completes no message yields no event" do
      binary = Stream.encode(plain_schema(), plain_batches())
      {schema_frame, schema_size} = Stream.schema_message_frame(plain_schema())
      assert IO.iodata_length(schema_frame) == schema_size

      decoder = Stream.decoder()
      assert decoder.schema == nil

      <<head::binary-size(^schema_size), next::binary-size(5), rest::binary>> = binary
      {most, last} = String.split_at(head, schema_size - 1)

      assert {:ok, [], decoder} = Stream.feed(decoder, most)
      assert {:ok, [], decoder} = Stream.feed(decoder, <<>>)
      assert {:ok, [{:schema, _}], decoder} = Stream.feed(decoder, last)
      assert {:ok, [], decoder} = Stream.feed(decoder, next)
      assert {:ok, [_, _, _, :end_of_stream], _decoder} = Stream.feed(decoder, rest)
    end

    test "buffers of a batch do not reference earlier messages" do
      big = plain_batch(Enum.to_list(1..2000))
      small = plain_batch([1])
      binary = Stream.encode(plain_schema(), [big, small])

      events = feed_in_chunks(binary, [1000])
      assert [_, {:record_batch, ^big, _}, {:record_batch, decoded_small, _}, _] = events

      # The small batch arrived after the big one was complete; whatever
      # its buffers are cut from, it is not the big batch's message.
      [numbers, _strings] = decoded_small.columns
      assert :binary.referenced_byte_size(numbers.values) < 2000
    end

    test "a stream may end at a message boundary without an end-of-stream marker" do
      binary = Stream.encode(plain_schema(), plain_batches())
      without_eos = binary_part(binary, 0, byte_size(binary) - 8)

      assert [{:schema, _}, _, _, _] = feed_in_chunks(without_eos, [50])
      assert {:ok, %{batches: [_, _, _]}} = Stream.decode(without_eos)
    end

    test "bytes after the end-of-stream marker are ignored" do
      binary = Stream.encode(plain_schema(), plain_batches())

      assert {:ok, events, decoder} = Stream.feed(Stream.decoder(), binary <> "trailing")
      assert List.last(events) == :end_of_stream
      assert {:ok, [], decoder} = Stream.feed(decoder, "more of it")
      assert :ok = Stream.finish(decoder)
    end

    test "finish/1 reports a stream that stops inside a message" do
      binary = Stream.encode(plain_schema(), plain_batches())
      {:ok, _events, decoder} = Stream.feed(Stream.decoder(), binary_part(binary, 0, 300))

      assert {:error, %Arrow.DecodeError{kind: :malformed, message: message}} =
               Stream.finish(decoder)

      assert message =~ "truncated stream"
    end

    test "finish/1 reports a stream without a schema" do
      assert {:error, %Arrow.DecodeError{kind: :malformed, message: message}} =
               Stream.finish(Stream.decoder())

      assert message =~ "before Schema"

      assert {:error, %Arrow.DecodeError{kind: :malformed}} =
               Stream.feed(Stream.decoder(), Stream.eos())
    end

    test "an error is delivered after the events that precede it, and then sticks" do
      binary = Stream.encode(plain_schema(), plain_batches())
      # A second Schema message where the end-of-stream marker was.
      bad =
        binary_part(binary, 0, byte_size(binary) - 8) <>
          frame(Stream.schema_message_frame(plain_schema()))

      assert {:ok, [{:schema, _}, _, _, _], decoder} = Stream.feed(Stream.decoder(), bad)
      assert {:error, %Arrow.DecodeError{message: message} = error} = Stream.feed(decoder, <<>>)
      assert message =~ "duplicate Schema"
      assert {:error, ^error} = Stream.finish(decoder)

      # With nothing before it in the chunk, the error comes at once.
      {:ok, _, decoder} =
        Stream.feed(Stream.decoder(), binary_part(binary, 0, byte_size(binary) - 8))

      assert {:error, ^error} =
               Stream.feed(decoder, frame(Stream.schema_message_frame(plain_schema())))
    end

    test "validate: :full applies to every batch" do
      schema = Arrow.schema([Arrow.field("s", Type.utf8())])

      bad = %{
        utf8(["a", "b", "c"])
        | offsets: <<0::little-32, 3::little-32, 1::little-32, 3::little-32>>
      }

      binary = Stream.encode(schema, [Arrow.record_batch(schema, [bad])])

      assert {:ok, [_, {:record_batch, _, _}, _], _} = Stream.feed(Stream.decoder(), binary)

      assert {:ok, [{:schema, _}], decoder} = Stream.feed(Stream.decoder(validate: :full), binary)
      assert {:error, %Arrow.DecodeError{kind: :malformed}} = Stream.finish(decoder)
    end

    test "invalid options raise" do
      assert_raise ArgumentError, fn -> Stream.decoder(max_message_size: 0) end
      assert_raise ArgumentError, fn -> Stream.decoder(validate: :none) end
      assert_raise ArgumentError, fn -> Stream.decoder(limit: 1) end
    end
  end

  describe "bounded buffering" do
    test "a message larger than :max_message_size is refused before it is buffered" do
      batch = plain_batch(Enum.to_list(1..1000))
      binary = Stream.encode(plain_schema(), [batch])
      {_, schema_size} = Stream.schema_message_frame(plain_schema())
      {_, meta_len, body_len} = Stream.record_batch_message_frame(batch)

      # Large enough for the schema and the batch's metadata, not its body.
      decoder = Stream.decoder(max_message_size: meta_len + body_len - 1)

      head = binary_part(binary, 0, schema_size + meta_len)

      assert {:ok, [{:schema, _}], decoder} = Stream.feed(decoder, head)

      assert {:error, %Arrow.DecodeError{kind: :unsupported, message: message}} =
               Stream.finish(decoder)

      assert message =~ ":max_message_size"

      assert [_, {:record_batch, ^batch, _}, _] =
               feed_in_chunks(
                 binary,
                 [100],
                 Stream.decoder(max_message_size: meta_len + body_len)
               )
    end

    test "a hostile metadata length is refused from its 8-byte prefix alone" do
      prefix = <<0xFFFFFFFF::little-32, 0x7FFFFFFF::little-32>>

      assert {:error, %Arrow.DecodeError{kind: :unsupported}} =
               Stream.feed(Stream.decoder(), prefix)

      # Without a limit it is only a stream that never completes.
      assert {:ok, [], decoder} = Stream.feed(Stream.decoder(max_message_size: :infinity), prefix)
      assert {:error, %Arrow.DecodeError{kind: :malformed}} = Stream.finish(decoder)
    end

    test "the decoder holds no more than the message in progress" do
      batches = for i <- 1..50, do: plain_batch(Enum.to_list(i..(i + 20)))
      binary = Stream.encode(plain_schema(), batches)

      largest =
        batches
        |> Enum.map(&IO.iodata_length(elem(Stream.record_batch_message_frame(&1), 0)))
        |> Enum.max()

      {decoder, held} =
        for <<chunk::binary-size(16) <- binary>>, reduce: {Stream.decoder(), 0} do
          {decoder, held} ->
            {:ok, _events, decoder} = Stream.feed(decoder, chunk)
            {decoder, max(held, IO.iodata_length(decoder.pending))}
        end

      assert decoder.schema == plain_schema()
      assert held <= largest
    end
  end

  describe "legacy (pre-0.15) framing without continuation markers" do
    defp legacy(frame), do: binary_part(frame, 4, byte_size(frame) - 4)

    test "is accepted by the stream decoders" do
      [batch | _] = plain_batches()

      binary =
        legacy(frame(Stream.schema_message_frame(plain_schema()))) <>
          legacy(frame(Stream.record_batch_message_frame(batch))) <> <<0::32>>

      assert {:ok, %{schema: schema, batches: [^batch]}} = Stream.decode(binary)
      assert schema == plain_schema()

      assert [{:schema, _}, {:record_batch, ^batch, _}, :end_of_stream] =
               feed_in_chunks(binary, [3])
    end

    test "may be mixed with the current framing, per message" do
      [batch | _] = plain_batches()

      binary =
        legacy(frame(Stream.schema_message_frame(plain_schema()))) <>
          frame(Stream.record_batch_message_frame(batch)) <> Stream.eos()

      assert {:ok, %{batches: [^batch]}} = Stream.decode(binary)
    end
  end

  ## ---------------------------------------------------------------------
  ## Dictionary replacement
  ## ---------------------------------------------------------------------

  describe "dictionary replacement mid-stream" do
    test "the incremental decoder pairs every batch with its own dictionary" do
      events = feed_in_chunks(replacement_stream(), [replacement_stream() |> byte_size()])

      assert [
               {:schema, _},
               {:dictionary, 0, first},
               {:record_batch, _, %{0 => first}},
               {:dictionary, 0, second},
               {:record_batch, _, %{0 => second}},
               :end_of_stream
             ] = events

      assert Logical.to_list(first) == ["a", "b"]
      assert Logical.to_list(second) == ["X", "Y"]
      assert resolve(events) == [["a", "b"], ["X", "Y"]]

      for sizes <- [[1], [13], [100, 1]] do
        assert resolve(feed_in_chunks(replacement_stream(), sizes)) == [["a", "b"], ["X", "Y"]]
      end
    end

    test "decode/2 refuses rather than misread the earlier batches" do
      assert {:error, %Arrow.DecodeError{kind: :unsupported, message: message}} =
               Stream.decode(replacement_stream())

      assert message =~ "dictionary 0 is replaced after record batches"
      assert message =~ "incremental decoder"

      assert_raise Arrow.DecodeError, ~r/replaced/, fn -> Stream.decode!(replacement_stream()) end
    end

    test "decode/2 accepts a replacement before any batch" do
      binary =
        IO.iodata_to_binary([
          frame(Stream.schema_message_frame(dict_schema())),
          frame(Stream.dictionary_batch_message_frame(0, utf8(["a", "b"]))),
          frame(Stream.dictionary_batch_message_frame(0, utf8(["X", "Y"]))),
          frame(Stream.record_batch_message_frame(dict_batch([1, 0]))),
          Stream.eos()
        ])

      assert {:ok, %{dictionaries: dictionaries, batches: [batch]}} = Stream.decode(binary)
      assert Logical.to_list(hd(batch.columns), dictionaries) == ["Y", "X"]
    end

    test "decode/2 accepts a dictionary that is sent again unchanged" do
      binary =
        IO.iodata_to_binary([
          frame(Stream.schema_message_frame(dict_schema())),
          frame(Stream.dictionary_batch_message_frame(0, utf8(["a", "b"]))),
          frame(Stream.record_batch_message_frame(dict_batch([1, 0]))),
          frame(Stream.dictionary_batch_message_frame(0, utf8(["a", "b"]))),
          frame(Stream.record_batch_message_frame(dict_batch([0, 0]))),
          Stream.eos()
        ])

      assert {:ok, %{dictionaries: dictionaries, batches: [first, second]}} =
               Stream.decode(binary)

      assert Logical.to_list(hd(first.columns), dictionaries) == ["b", "a"]
      assert Logical.to_list(hd(second.columns), dictionaries) == ["a", "a"]
    end

    test "a delta dictionary is unsupported in both decoders" do
      data = %{
        length: 0,
        nodes: [%{length: 0, null_count: 0}],
        buffers: List.duplicate(%{offset: 0, length: 0}, 3)
      }

      {:ok, metadata} =
        Flatbuf.encode_message(%{
          version: :V5,
          header: {:DictionaryBatch, %{id: 0, data: data, isDelta: true}},
          bodyLength: 0
        })

      pad = rem(8 - rem(byte_size(metadata), 8), 8)

      delta =
        <<0xFFFFFFFF::little-32, byte_size(metadata) + pad::little-32, metadata::binary,
          0::size(pad)-unit(8)>>

      binary = frame(Stream.schema_message_frame(dict_schema())) <> delta <> Stream.eos()

      assert {:error, %Arrow.DecodeError{kind: :unsupported, message: message}} =
               Stream.decode(binary)

      assert message =~ "delta"

      assert {:ok, [{:schema, _}], decoder} = Stream.feed(Stream.decoder(), binary)
      assert {:error, %Arrow.DecodeError{kind: :unsupported}} = Stream.finish(decoder)
    end
  end

  ## ---------------------------------------------------------------------
  ## iodata encoders
  ## ---------------------------------------------------------------------

  describe "encode_to_iodata/3" do
    test "is the unflattened form of encode/3" do
      dictionaries = %{0 => utf8(["a", "b"])}
      batches = [dict_batch([0, 1, 1]), dict_batch([])]

      for module <- [Stream, IpcFile] do
        iodata = module.encode_to_iodata(dict_schema(), batches, dictionaries)

        refute is_binary(iodata)
        assert IO.iodata_to_binary(iodata) == module.encode(dict_schema(), batches, dictionaries)

        assert {:ok, %{batches: ^batches, dictionaries: ^dictionaries}} =
                 module.decode(IO.iodata_to_binary(iodata))
      end

      assert IO.iodata_to_binary(Stream.encode_to_iodata(plain_schema(), [])) ==
               Stream.encode(plain_schema(), [])

      assert IO.iodata_to_binary(IpcFile.encode_to_iodata(plain_schema(), [])) ==
               IpcFile.encode(plain_schema(), [])
    end

    test "carries the batch's own buffers, not copies of them" do
      values = :binary.copy(<<7::little-64>>, 100_000)
      schema = Arrow.schema([Arrow.field("n", Type.int64())])

      batch =
        Arrow.record_batch(schema, [Array.new(Type.int64(), length: 100_000, values: values)])

      {frame, meta_len, body_len} = Stream.record_batch_message_frame(batch)
      assert body_len == 800_000
      assert IO.iodata_length(frame) == meta_len + body_len

      for iodata <- [
            frame,
            Stream.encode_to_iodata(schema, [batch]),
            IpcFile.encode_to_iodata(schema, [batch])
          ] do
        parts = List.flatten(iodata)
        assert Enum.any?(parts, &:erts_debug.same(&1, values))

        # Everything that is not the buffer itself is small.
        assert IO.iodata_length(iodata) - byte_size(values) < 2_000
      end
    end

    test "a buffer longer than its array needs contributes only what is needed" do
      schema = Arrow.schema([Arrow.field("b", Type.bool())])
      column = Array.new(Type.bool(), length: 3, values: <<0b101, 0xFF, 0xFF>>)
      binary = Stream.encode(schema, [Arrow.record_batch(schema, [column])])

      assert {:ok, %{batches: [%{columns: [decoded]}]}} = Stream.decode(binary)
      assert decoded.values == <<0b101>>
    end
  end

  ## ---------------------------------------------------------------------
  ## Random-access file reader
  ## ---------------------------------------------------------------------

  describe "File.reader/2" do
    setup do
      batches = for i <- 0..4, do: plain_batch(Enum.to_list((i * 10)..(i * 10 + i)))
      %{batches: batches, binary: IpcFile.encode(plain_schema(), batches)}
    end

    test "reads the footer, then single batches, over a binary", %{
      batches: batches,
      binary: binary
    } do
      assert {:ok, reader} = IpcFile.reader(binary)
      assert reader.schema == plain_schema()
      assert IpcFile.batch_count(reader) == 5
      assert {:ok, %{}} = IpcFile.read_dictionaries(reader)

      for {batch, index} <- Enum.with_index(batches) do
        assert {:ok, ^batch} = IpcFile.read_batch(reader, index)
        assert {:ok, length} = IpcFile.batch_length(reader, index)
        assert length == batch.length
      end

      assert :ok = IpcFile.close(reader)
    end

    test "a batch index out of range is an error", %{binary: binary} do
      {:ok, reader} = IpcFile.reader(binary)

      assert {:error, %Arrow.DecodeError{kind: :malformed, message: message}} =
               IpcFile.read_batch(reader, 5)

      assert message =~ "record batch 5 is out of range: the file has 5"
      assert {:error, %Arrow.DecodeError{}} = IpcFile.batch_length(reader, 99)
    end

    test "reads only what is asked for", %{batches: batches, binary: binary} do
      test = self()

      read = fn offset, length ->
        send(test, {:read, offset, length})
        {:ok, binary_part(binary, offset, length)}
      end

      assert {:ok, reader} = IpcFile.reader({read, byte_size(binary)})

      # Opening: the leading magic, the trailer, the footer.
      assert_received {:read, 0, 8}
      assert_received {:read, trailer_offset, 10}
      assert_received {:read, footer_offset, footer_length}
      assert trailer_offset == byte_size(binary) - 10
      assert footer_offset + footer_length == trailer_offset
      refute_received {:read, _, _}

      # A batch: one read of exactly its message.
      batch = Enum.at(batches, 3)
      {_, meta_len, body_len} = Stream.record_batch_message_frame(batch)
      assert {:ok, ^batch} = IpcFile.read_batch(reader, 3)
      assert_received {:read, offset, length}
      assert length == meta_len + body_len
      assert offset > 8 and offset + length <= footer_offset
      refute_received {:read, _, _}

      # A batch's row count: its metadata only.
      assert {:ok, 4} = IpcFile.batch_length(reader, 3)
      assert_received {:read, ^offset, ^meta_len}
      refute_received {:read, _, _}
    end

    @tag :tmp_dir
    test "reads a file on disk without loading it", %{
      batches: batches,
      binary: binary,
      tmp_dir: tmp
    } do
      path = Path.join(tmp, "data.arrow")
      File.write!(path, binary)

      assert {:ok, reader} = IpcFile.open(path)
      assert reader.schema == plain_schema()
      assert IpcFile.batch_count(reader) == 5
      assert {:ok, batch} = IpcFile.read_batch(reader, 4)
      assert batch == Enum.at(batches, 4)
      assert :ok = IpcFile.close(reader)

      # The device is closed: reading now fails as an IO error.
      assert {:error, {:io, _}} = IpcFile.read_batch(reader, 0)

      # A device the caller opened, raw or not.
      for modes <- [[:read, :binary], [:read, :binary, :raw]] do
        device = File.open!(path, modes)
        assert {:ok, reader} = IpcFile.reader(device)
        assert {:ok, batch} = IpcFile.read_batch(reader, 1)
        assert batch == Enum.at(batches, 1)
        assert :ok = IpcFile.close(reader)
        assert :ok = File.close(device)
      end
    end

    @tag :tmp_dir
    test "open/2 reports a missing file and a file that is not Arrow", %{tmp_dir: tmp} do
      assert {:error, {:io, :enoent}} = IpcFile.open(Path.join(tmp, "missing.arrow"))

      path = Path.join(tmp, "not.arrow")
      File.write!(path, String.duplicate("not an arrow file ", 10))
      assert {:error, %Arrow.DecodeError{kind: :malformed}} = IpcFile.open(path)
    end

    test "a source that fails or runs short", %{binary: binary} do
      size = byte_size(binary)

      assert {:error, {:io, :eio}} = IpcFile.reader({fn _, _ -> {:error, :eio} end, size})

      assert {:error, %Arrow.DecodeError{kind: :malformed, message: message}} =
               IpcFile.reader({fn _, _ -> :eof end, size})

      assert message =~ "the file ended while reading"

      short = fn offset, length -> {:ok, binary_part(binary, offset, max(length - 1, 0))} end
      assert {:error, %Arrow.DecodeError{kind: :malformed}} = IpcFile.reader({short, size})

      # The source goes away after opening.
      {:ok, agent} = Agent.start_link(fn -> :ok end)

      read = fn offset, length ->
        Agent.get(agent, fn
          :ok -> {:ok, binary_part(binary, offset, length)}
          :gone -> {:error, :enodev}
        end)
      end

      assert {:ok, reader} = IpcFile.reader({read, size})
      assert {:ok, _} = IpcFile.read_batch(reader, 0)
      Agent.update(agent, fn _ -> :gone end)
      assert {:error, {:io, :enodev}} = IpcFile.read_batch(reader, 0)
      assert {:error, {:io, :enodev}} = IpcFile.batch_length(reader, 0)
    end

    test "something that is not a source raises" do
      assert_raise ArgumentError, ~r/expected a binary, an IO device/, fn ->
        IpcFile.reader(:nope)
      end
    end

    test "dictionaries are read through the footer" do
      dictionaries = %{0 => utf8(["a", "b"])}
      binary = IpcFile.encode(dict_schema(), [dict_batch([1, 0, 1])], dictionaries)

      assert {:ok, reader} = IpcFile.reader(binary, validate: :full)
      assert {:ok, ^dictionaries} = IpcFile.read_dictionaries(reader)
      assert {:ok, batch} = IpcFile.read_batch(reader, 0)
      assert Logical.to_list(hd(batch.columns), dictionaries) == ["b", "a", "b"]
    end

    test "validate: :full bounds-checks dictionary indices" do
      binary = IpcFile.encode(dict_schema(), [dict_batch([1, 5])], %{0 => utf8(["a", "b"])})

      assert {:ok, _} = IpcFile.decode(binary)

      assert {:error, %Arrow.DecodeError{kind: :malformed, message: message}} =
               IpcFile.decode(binary, validate: :full)

      assert message =~ "dictionary index 5"

      {:ok, reader} = IpcFile.reader(binary, validate: :full)
      assert {:error, %Arrow.DecodeError{kind: :malformed}} = IpcFile.read_batch(reader, 0)
    end
  end

  ## ---------------------------------------------------------------------
  ## Incremental file writer
  ## ---------------------------------------------------------------------

  describe "File.writer/2, write_batch/2, finish/1" do
    test "the pieces concatenate to what encode/3 produces" do
      batches = plain_batches()

      {head, writer} = IpcFile.writer(plain_schema())
      {pieces, writer} = Enum.map_reduce(batches, writer, &IpcFile.write_batch(&2, &1))
      tail = IpcFile.finish(writer)

      binary = IO.iodata_to_binary([head, pieces, tail])
      assert binary == IpcFile.encode(plain_schema(), batches)
      assert {:ok, %{batches: ^batches}} = IpcFile.decode(binary)
    end

    @tag :tmp_dir
    test "batches are appended to a file as they are produced", %{tmp_dir: tmp} do
      path = Path.join(tmp, "log.arrow")
      device = File.open!(path, [:write, :binary, :raw])

      {head, writer} = IpcFile.writer(plain_schema())
      :ok = :file.write(device, head)

      writer =
        Enum.reduce(1..20, writer, fn i, writer ->
          {bytes, writer} = IpcFile.write_batch(writer, plain_batch([i]))
          :ok = :file.write(device, bytes)
          writer
        end)

      # The writer holds no batch data: only the schema and block entries.
      assert :erts_debug.flat_size(writer) < 2_000

      :ok = :file.write(device, IpcFile.finish(writer))
      :ok = File.close(device)

      assert {:ok, reader} = IpcFile.open(path)
      assert IpcFile.batch_count(reader) == 20
      assert {:ok, batch} = IpcFile.read_batch(reader, 12)
      assert batch == plain_batch([13])
      IpcFile.close(reader)
    end

    test "dictionaries may be given up front or written later" do
      values = utf8(["a", "b"])
      batch = dict_batch([1, 1, 0])
      expected = IpcFile.encode(dict_schema(), [batch], %{0 => values})

      {head, writer} = IpcFile.writer(dict_schema(), %{0 => values})
      {piece, writer} = IpcFile.write_batch(writer, batch)
      assert IO.iodata_to_binary([head, piece, IpcFile.finish(writer)]) == expected

      {head, writer} = IpcFile.writer(dict_schema())
      {dictionary, writer} = IpcFile.write_dictionary(writer, 0, values)
      {piece, writer} = IpcFile.write_batch(writer, batch)
      assert IO.iodata_to_binary([head, dictionary, piece, IpcFile.finish(writer)]) == expected
    end

    test "a batch before its dictionary, or a second dictionary for an id, is refused" do
      {_head, writer} = IpcFile.writer(dict_schema())

      assert_raise ArgumentError, ~r/id 0, but that dictionary has not been written/, fn ->
        IpcFile.write_batch(writer, dict_batch([0]))
      end

      {_bytes, writer} = IpcFile.write_dictionary(writer, 0, utf8(["a"]))

      assert_raise ArgumentError, ~r/does not allow replacing a dictionary/, fn ->
        IpcFile.write_dictionary(writer, 0, utf8(["b"]))
      end

      assert_raise ArgumentError, ~r/no referencing field/, fn ->
        IpcFile.write_dictionary(writer, 4, utf8(["b"]))
      end
    end

    test "a batch of another schema, or an inconsistent one, is refused" do
      {_head, writer} = IpcFile.writer(plain_schema())

      assert_raise ArgumentError, ~r/different schema/, fn ->
        IpcFile.write_batch(writer, dict_batch([0]))
      end

      [n, s] = plain_batch([1, 2]).columns
      bad = %{plain_batch([1, 2]) | columns: [%{n | values: <<>>}, s]}

      assert_raise ArgumentError, ~r/values buffer is 0 bytes/, fn ->
        IpcFile.write_batch(writer, bad)
      end
    end

    test "a file that was never finished is still readable as a stream" do
      batches = plain_batches()
      {head, writer} = IpcFile.writer(plain_schema())
      {pieces, _writer} = Enum.map_reduce(batches, writer, &IpcFile.write_batch(&2, &1))

      # Power is lost half-way through writing a fourth batch.
      {partial, _} = IpcFile.write_batch(writer, plain_batch([9, 9, 9]))
      partial = binary_part(IO.iodata_to_binary(partial), 0, 100)
      unfinished = IO.iodata_to_binary([head, pieces, partial])

      assert {:error, %Arrow.DecodeError{kind: :malformed}} = IpcFile.decode(unfinished)

      <<"ARROW1", 0, 0, stream::binary>> = unfinished
      assert {:ok, events, decoder} = Stream.feed(Stream.decoder(), stream)
      assert [{:schema, _} | recovered] = events
      assert for({:record_batch, batch, _} <- recovered, do: batch) == batches
      assert {:error, %Arrow.DecodeError{kind: :malformed}} = Stream.finish(decoder)
    end
  end

  describe "a file with two dictionaries for one id" do
    test "is rejected: the file format has no replacement" do
      schema_frame = frame(Stream.schema_message_frame(dict_schema()))
      first = frame(Stream.dictionary_batch_message_frame(0, utf8(["a", "b"])))
      second = frame(Stream.dictionary_batch_message_frame(0, utf8(["X", "Y"])))
      {_, meta_len, body_len} = Stream.dictionary_batch_message_frame(0, utf8(["a", "b"]))

      block = fn offset -> %{offset: offset, metaDataLength: meta_len, bodyLength: body_len} end
      first_at = 8 + byte_size(schema_frame)

      file = fn blocks ->
        footer = Arrow.Ipc.Metadata.encode_footer(dict_schema(), blocks, [])

        IO.iodata_to_binary([
          "ARROW1\0\0",
          schema_frame,
          first,
          second,
          Stream.eos(),
          footer,
          <<byte_size(footer)::little-32>>,
          "ARROW1"
        ])
      end

      assert {:error, %Arrow.DecodeError{kind: :malformed, message: message}} =
               IpcFile.decode(file.([block.(first_at), block.(first_at + byte_size(first))]))

      assert message =~ "more than one dictionary for id 0"

      # The same block listed twice is the same dictionary: harmless.
      assert {:ok, %{dictionaries: %{0 => _}}} =
               IpcFile.decode(file.([block.(first_at), block.(first_at)]))
    end
  end
end
