# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.Ipc.CompressionEncodeTest do
  @moduledoc """
  The `:compression` option of the encoders: every path that writes a
  record batch or a dictionary — whole streams and files, the lazy stream
  encoder, both writers and the frame builders.

  What is written is read back by this library's decoders (themselves
  tested against pyarrow's and liblz4's output) and compared with the
  decode of the same data written plain. The compressor underneath is
  tested in `Arrow.Ipc.CompressionWriteTest`.
  """

  use ExUnit.Case, async: true

  @moduletag :tmp_dir

  alias Arrow.{Array, Type}
  alias Arrow.Ipc.{Compression, Metadata, Stream}
  alias Arrow.Ipc.File, as: IpcFile

  @zstd Compression.zstd_available?()
  @codecs if @zstd, do: [:lz4_frame, :zstd], else: [:lz4_frame]

  ## ---------------------------------------------------------------------
  ## Fixtures
  ## ---------------------------------------------------------------------

  defp schema do
    Arrow.schema([
      Arrow.field("id", Type.int64(), nullable: false),
      Arrow.field("name", Type.utf8()),
      Arrow.field("tags", Type.list(), children: [Arrow.field("item", Type.utf8())]),
      Arrow.field("level", Type.utf8(), dictionary: Arrow.dictionary_encoding(7, Type.int16()))
    ])
  end

  # `rows` rows that compress well, starting at `from`.
  defp batch(rows, from \\ 0) do
    range = from..(from + rows - 1)//1
    schema = schema()

    Arrow.record_batch(
      schema,
      [
        Array.from_list(Type.int64(), Enum.to_list(range)),
        Array.from_list(
          Type.utf8(),
          Enum.map(range, &if(rem(&1, 7) == 0, do: nil, else: "name #{rem(&1, 20)}"))
        ),
        Array.from_list(
          Enum.at(schema.fields, 2),
          Enum.map(range, &if(rem(&1, 5) == 0, do: nil, else: List.duplicate("tag", rem(&1, 3))))
        ),
        Array.dictionary(
          7,
          Array.from_list(Type.int16(), Enum.map(range, &if(rem(&1, 9) == 0, do: nil, else: 0)))
        )
      ],
      length: rows
    )
  end

  # A dictionary large enough to be worth compressing.
  defp dictionary(entries \\ 200),
    do: Array.from_list(Type.utf8(), Enum.map(1..entries, &"level #{rem(&1, 10)}"))

  defp dictionaries, do: %{7 => dictionary()}
  defp batches, do: [batch(2000), batch(0), batch(1, 5), batch(3000, 100)]

  defp noise(size) do
    {bytes, _state} = :rand.bytes_s(size, :rand.seed_s(:exsss, {4, 5, 6}))
    bytes
  end

  defp noise_schema, do: Arrow.schema([Arrow.field("blob", Type.binary())])

  # A batch no codec makes smaller.
  defp noise_batch do
    Arrow.record_batch(noise_schema(), [
      Array.new(Type.binary(),
        length: 1,
        offsets: <<0::little-32, 4096::little-32>>,
        values: noise(4096)
      )
    ])
  end

  # The messages of a stream in the current framing, as
  # `{header variant, compression, body}`.
  defp messages(<<0xFFFFFFFF::little-32, 0::32, _::binary>>), do: []
  defp messages(<<>>), do: []

  defp messages(<<0xFFFFFFFF::little-32, len::little-32, rest::binary>>) do
    <<metadata::binary-size(^len), rest::binary>> = rest
    message = Metadata.decode_message(metadata)
    body_length = message.bodyLength
    <<body::binary-size(^body_length), rest::binary>> = rest

    compression =
      case message.header do
        {:RecordBatch, fb} -> fb.compression
        {:DictionaryBatch, fb} -> fb.data.compression
        {:Schema, _} -> nil
      end

    [{elem(message.header, 0), compression, body} | messages(rest)]
  end

  defp fb(:lz4_frame), do: %{codec: :LZ4_FRAME, method: :BUFFER}
  defp fb(:zstd), do: %{codec: :ZSTD, method: :BUFFER}

  # The stream held in a file: what lies between the magic and the footer.
  defp file_messages(file), do: messages(binary_part(file, 8, byte_size(file) - 8))

  defp events(binary, opts \\ []) do
    assert {:ok, events, decoder} = Stream.feed(Stream.decoder(opts), binary)
    assert :ok = Stream.finish(decoder)
    events
  end

  ## ---------------------------------------------------------------------
  ## Whole streams and files
  ## ---------------------------------------------------------------------

  for codec <- @codecs do
    describe "compression: #{inspect(codec)}" do
      @codec codec

      test "a stream decodes to what the plain stream decodes to, and is smaller" do
        plain = Stream.encode(schema(), batches(), dictionaries())
        binary = Stream.encode(schema(), batches(), dictionaries(), compression: @codec)

        assert byte_size(binary) < div(byte_size(plain), 2)
        assert {:ok, expected} = Stream.decode(plain)
        assert Stream.decode(binary) == {:ok, expected}
        assert Stream.decode(binary, validate: :full) == {:ok, expected}
        assert expected.batches == batches()
        assert expected.dictionaries == dictionaries()
      end

      test "the messages say how they are compressed; a body that does not shrink is plain" do
        binary = Stream.encode(schema(), batches(), dictionaries(), compression: @codec)
        plain = Stream.encode(schema(), batches(), dictionaries())
        codec = fb(@codec)

        assert [
                 {:Schema, nil, <<>>},
                 {:DictionaryBatch, ^codec, _},
                 {:RecordBatch, ^codec, _},
                 # no rows: only the first offsets, nothing to gain
                 {:RecordBatch, nil, _},
                 # one row: the prefixes would cost more than is saved
                 {:RecordBatch, nil, one_row},
                 {:RecordBatch, ^codec, _}
               ] = messages(binary)

        assert {:RecordBatch, nil, ^one_row} = Enum.at(messages(plain), 4)
      end

      test "encode_to_iodata/4 is the same bytes" do
        iodata = Stream.encode_to_iodata(schema(), batches(), dictionaries(), compression: @codec)

        assert IO.iodata_to_binary(iodata) ==
                 Stream.encode(schema(), batches(), dictionaries(), compression: @codec)

        iodata =
          IpcFile.encode_to_iodata(schema(), batches(), dictionaries(), compression: @codec)

        assert IO.iodata_to_binary(iodata) ==
                 IpcFile.encode(schema(), batches(), dictionaries(), compression: @codec)
      end

      test "the incremental decoder reads it in chunks of any size" do
        binary = Stream.encode(schema(), batches(), dictionaries(), compression: @codec)
        expected = events(Stream.encode(schema(), batches(), dictionaries()))

        assert events(binary) == expected

        for size <- [1, 7, 4096] do
          chunks = for <<chunk::binary-size(^size) <- binary>>, do: chunk

          tail =
            binary_part(
              binary,
              byte_size(binary) - rem(byte_size(binary), size),
              rem(byte_size(binary), size)
            )

          assert Enum.to_list(Stream.stream!(chunks ++ [tail])) == expected
        end
      end

      test ":max_message_size holds for what a body written here expands to" do
        binary = Stream.encode(schema(), [batch(5000)], dictionaries(), compression: @codec)
        limit = byte_size(binary)
        assert limit < byte_size(Stream.encode(schema(), [batch(5000)], dictionaries())) - 10_000

        # Every message is smaller than the limit as it is stored.
        assert {:error, %Arrow.DecodeError{kind: :unsupported, message: message}} =
                 Stream.decode(binary, max_message_size: limit)

        assert {:ok, _events, decoder} =
                 Stream.feed(Stream.decoder(max_message_size: limit), binary)

        assert {:error, %Arrow.DecodeError{kind: :unsupported}} = Stream.finish(decoder)

        assert message =~ "once decompressed"
      end

      test "a file decodes to what the plain file decodes to" do
        plain = IpcFile.encode(schema(), batches(), dictionaries())
        binary = IpcFile.encode(schema(), batches(), dictionaries(), compression: @codec)

        assert byte_size(binary) < div(byte_size(plain), 2)
        assert {:ok, expected} = IpcFile.decode(plain)
        assert IpcFile.decode(binary) == {:ok, expected}
        assert IpcFile.decode(binary, validate: :full) == {:ok, expected}
        assert expected.batches == batches()
      end

      test "the footer of a file records the bodies as they were written" do
        binary = IpcFile.encode(schema(), batches(), dictionaries(), compression: @codec)

        <<footer_length::little-signed-32, "ARROW1">> =
          binary_part(binary, byte_size(binary) - 10, 10)

        footer_start = byte_size(binary) - 10 - footer_length
        footer = Metadata.decode_footer(binary_part(binary, footer_start, footer_length))

        blocks = footer.dictionaries ++ footer.batches
        bodies = for {kind, _, body} <- file_messages(binary), kind != :Schema, do: body
        assert Enum.map(blocks, & &1.bodyLength) == Enum.map(bodies, &byte_size/1)

        # The Blocks tile the file from the first dictionary to the
        # end-of-stream marker before the footer.
        end_of_data =
          Enum.reduce(blocks, hd(blocks).offset, fn block, offset ->
            assert block.offset == offset
            offset + block.metaDataLength + block.bodyLength
          end)

        assert end_of_data == footer_start - 8
      end

      test "random access to a compressed file", %{tmp_dir: tmp} do
        path = Path.join(tmp, "compressed.arrow")

        File.write!(
          path,
          IpcFile.encode_to_iodata(schema(), batches(), dictionaries(), compression: @codec)
        )

        batches = batches()

        assert {:ok, reader} = IpcFile.open(path, validate: :full)
        assert IpcFile.batch_count(reader) == 4
        assert IpcFile.read_dictionaries(reader) == {:ok, dictionaries()}

        for index <- [3, 0, 2, 1] do
          assert IpcFile.read_batch(reader, index) == {:ok, Enum.at(batches, index)}
          assert IpcFile.batch_length(reader, index) == {:ok, Enum.at(batches, index).length}
        end

        assert Enum.to_list(IpcFile.stream!(reader)) == batches
        assert :ok = IpcFile.close(reader)

        assert {:ok, reader} = IpcFile.reader(File.read!(path), copy: true)
        assert IpcFile.read_batch(reader, 3) == {:ok, List.last(batches)}
      end

      test "the lazy encoder, into a file and back through the lazy decoder", %{tmp_dir: tmp} do
        path = Path.join(tmp, "lazy.arrows")
        batches = batches()
        pulled = :counters.new(1, [])

        lazy =
          Elixir.Stream.map(batches, fn batch ->
            :counters.add(pulled, 1, 1)
            batch
          end)

        frames = Stream.encode_stream(schema(), lazy, dictionaries(), compression: @codec)
        assert :counters.get(pulled, 1) == 0

        Enum.into(frames, File.stream!(path))
        assert :counters.get(pulled, 1) == 4

        assert File.read!(path) ==
                 Stream.encode(schema(), batches, dictionaries(), compression: @codec)

        read =
          for {:record_batch, batch, _} <- path |> File.stream!(999) |> Stream.stream!(),
              do: batch

        assert read == batches
      end

      test "the stream writer compresses dictionaries, deltas, replacements and batches" do
        schema = schema()
        more = Array.from_list(Type.utf8(), Enum.map(1..300, &"more #{rem(&1, 4)}"))
        other = Array.from_list(Type.utf8(), Enum.map(1..300, &"other #{rem(&1, 4)}"))

        write = fn opts ->
          {head, writer} = Stream.writer(schema, dictionaries(), opts)
          {a, writer} = Stream.write_batch(writer, batch(1000))
          {b, writer} = Stream.write_dictionary(writer, 7, more, delta: true)
          {c, writer} = Stream.write_batch(writer, batch(1000, 50))
          {d, writer} = Stream.write_dictionary(writer, 7, other)
          {e, writer} = Stream.write_batch(writer, batch(1000, 99))
          IO.iodata_to_binary([head, a, b, c, d, e, Stream.finish(writer)])
        end

        plain = write.([])
        binary = write.(compression: @codec)
        codec = fb(@codec)

        assert [nil, ^codec, ^codec, ^codec, ^codec, ^codec, ^codec] =
                 Enum.map(messages(binary), &elem(&1, 1))

        assert byte_size(binary) < div(byte_size(plain), 2)
        assert events(binary) == events(plain)
        assert events(binary, validate: :full) == events(plain)
        assert Stream.decode(binary) == Stream.decode(plain)

        assert [
                 _schema,
                 {:dictionary, 7, first},
                 _,
                 {:dictionary, 7, grown},
                 _,
                 {:dictionary, 7, ^other},
                 _,
                 :end_of_stream
               ] =
                 events(binary)

        assert first == dictionary()
        assert Array.to_list(grown) == Array.to_list(first) ++ Array.to_list(more)
      end

      test "the file writer compresses dictionaries, deltas and batches" do
        schema = schema()
        more = Array.from_list(Type.utf8(), Enum.map(1..300, &"more #{rem(&1, 4)}"))

        write = fn opts ->
          {head, writer} = IpcFile.writer(schema, opts)
          {dictionary, writer} = IpcFile.write_dictionary(writer, 7, dictionary())
          {a, writer} = IpcFile.write_batch(writer, batch(1000))
          {delta, writer} = IpcFile.write_dictionary(writer, 7, more, delta: true)
          {b, writer} = IpcFile.write_batch(writer, batch(1000, 50))
          IO.iodata_to_binary([head, dictionary, a, delta, b, IpcFile.finish(writer)])
        end

        plain = write.([])
        binary = write.(compression: @codec)
        codec = fb(@codec)

        assert [nil, ^codec, ^codec, ^codec, ^codec] =
                 Enum.map(file_messages(binary), &elem(&1, 1))

        assert byte_size(binary) < div(byte_size(plain), 2)
        assert {:ok, expected} = IpcFile.decode(plain)
        assert IpcFile.decode(binary, validate: :full) == {:ok, expected}
        assert Array.length(expected.dictionaries[7]) == 500

        # Cut short before the footer, it is a compressed stream.
        unfinished = binary_part(binary, 8, byte_size(binary) - 8)
        assert {:ok, events, _decoder} = Stream.feed(Stream.decoder(), unfinished)

        assert [batch(1000), batch(1000, 50)] ==
                 for({:record_batch, batch, _} <- events, do: batch)
      end

      test "the frame builders" do
        batch = batch(1000)
        codec = fb(@codec)

        assert {plain, plain_meta, plain_body} = Stream.record_batch_message_frame(batch)
        assert {frame, meta, body} = Stream.record_batch_message_frame(batch, compression: @codec)
        assert IO.iodata_length(frame) == meta + body
        assert IO.iodata_length(plain) == plain_meta + plain_body
        assert body < div(plain_body, 2)
        assert [{:RecordBatch, ^codec, _}] = messages(IO.iodata_to_binary(frame))

        values = dictionary()

        assert {frame, meta, body} =
                 Stream.dictionary_batch_message_frame(7, values, schema(),
                   compression: @codec,
                   delta: true
                 )

        assert IO.iodata_length(frame) == meta + body
        assert [{:DictionaryBatch, ^codec, _}] = messages(IO.iodata_to_binary(frame))

        # Without a schema, and with an explicit nil.
        assert {frame, _, _} =
                 Stream.dictionary_batch_message_frame(7, values, nil, compression: @codec)

        assert [{:DictionaryBatch, ^codec, _}] = messages(IO.iodata_to_binary(frame))

        assert Stream.record_batch_message_frame(batch, compression: nil) ==
                 Stream.record_batch_message_frame(batch)
      end

      test "sliced columns and buffers longer than their arrays need" do
        column = Array.from_list(Type.utf8(), Enum.map(1..2000, &"value #{rem(&1, 10)}"))

        numbers =
          Array.from_list(
            Type.int64(),
            Enum.map(1..2000, &if(rem(&1, 3) == 0, do: nil, else: &1))
          )

        long = %{
          numbers
          | values: numbers.values <> noise(64),
            validity: numbers.validity <> <<255, 255>>
        }

        schema = Arrow.schema([Arrow.field("s", Type.utf8()), Arrow.field("n", Type.int64())])

        batch =
          Arrow.record_batch(schema, [
            Array.slice(column, 500, 1000),
            Array.slice(long, 500, 1000)
          ])

        plain = Stream.encode(schema, [batch])
        binary = Stream.encode(schema, [batch], compression: @codec)
        assert [_, {:RecordBatch, %{method: :BUFFER}, _}] = messages(binary)
        assert Stream.decode(binary) == Stream.decode(plain)
      end

      test "a batch that does not shrink is written exactly as without the option" do
        for {schema, batch, dictionaries} <- [
              {noise_schema(), noise_batch(), %{}},
              {schema(), batch(1), %{7 => dictionary(1)}},
              {schema(), batch(0), %{7 => dictionary(1)}}
            ] do
          plain = Stream.encode(schema, [batch], dictionaries)
          assert Stream.encode(schema, [batch], dictionaries, compression: @codec) == plain

          assert IpcFile.encode(schema, [batch], dictionaries, compression: @codec) ==
                   IpcFile.encode(schema, [batch], dictionaries)

          assert Stream.record_batch_message_frame(batch, compression: @codec) ==
                   Stream.record_batch_message_frame(batch)

          # No compression table, and so no 8-byte prefixes to skip.
          assert Enum.all?(messages(plain), &match?({_, nil, _}, &1))
        end
      end

      test "an incompressible buffer is stored inside a body that does shrink" do
        schema =
          Arrow.schema([Arrow.field("blob", Type.binary()), Arrow.field("n", Type.int64())])

        blob = hd(noise_batch().columns)
        batch = Arrow.record_batch(schema, [blob, Array.from_list(Type.int64(), [7])])

        big =
          Arrow.record_batch(schema, [
            Array.new(Type.binary(),
              length: 50,
              offsets: for(i <- 0..50, into: <<>>, do: <<i * 100::little-32>>),
              values: noise(5000)
            ),
            Array.from_list(Type.int64(), List.duplicate(7, 50))
          ])

        binary = Stream.encode(schema, [batch, big], compression: @codec)
        codec = fb(@codec)
        # The first batch: 4096 bytes of noise and 20 bytes that do not
        # shrink by the 24 bytes of prefixes. The second: the offsets and
        # the numbers shrink, the noise is stored behind a -1 prefix.
        assert [_, {:RecordBatch, nil, _}, {:RecordBatch, ^codec, body}] = messages(binary)

        assert :binary.match(body, <<-1::64-signed-little, hd(big.columns).values::binary>>) !=
                 :nomatch

        assert Stream.decode(binary) == Stream.decode(Stream.encode(schema, [batch, big]))
      end
    end
  end

  ## ---------------------------------------------------------------------
  ## Options
  ## ---------------------------------------------------------------------

  describe "options" do
    test "may stand in the place of the dictionaries when there are none" do
      schema = Arrow.schema([Arrow.field("n", Type.int64())])
      batch = Arrow.record_batch(schema, [Array.from_list(Type.int64(), Enum.to_list(1..1000))])
      expected = Stream.encode(schema, [batch], %{}, compression: :lz4_frame)

      assert byte_size(expected) < byte_size(Stream.encode(schema, [batch]))
      assert Stream.encode(schema, [batch], compression: :lz4_frame) == expected

      assert IO.iodata_to_binary(
               Stream.encode_to_iodata(schema, [batch], compression: :lz4_frame)
             ) == expected

      assert schema
             |> Stream.encode_stream([batch], compression: :lz4_frame)
             |> Enum.to_list()
             |> IO.iodata_to_binary() ==
               expected

      {head, writer} = Stream.writer(schema, compression: :lz4_frame)
      {bytes, writer} = Stream.write_batch(writer, batch)
      assert IO.iodata_to_binary([head, bytes, Stream.finish(writer)]) == expected

      file = IpcFile.encode(schema, [batch], %{}, compression: :lz4_frame)
      assert IpcFile.encode(schema, [batch], compression: :lz4_frame) == file

      assert IO.iodata_to_binary(
               IpcFile.encode_to_iodata(schema, [batch], compression: :lz4_frame)
             ) == file

      {head, writer} = IpcFile.writer(schema, compression: :lz4_frame)
      {bytes, writer} = IpcFile.write_batch(writer, batch)
      assert IO.iodata_to_binary([head, bytes, IpcFile.finish(writer)]) == file
    end

    test "the calls without options are what they were" do
      plain = Stream.encode(schema(), batches(), dictionaries())
      assert Stream.encode(schema(), batches(), dictionaries(), []) == plain
      assert Stream.encode(schema(), batches(), dictionaries(), compression: nil) == plain
      assert Enum.all?(messages(plain), &match?({_, nil, _}, &1))

      schema = Arrow.schema([Arrow.field("n", Type.int64())])
      assert Stream.encode(schema, []) == Stream.encode(schema, [], %{})
      assert Stream.encode(schema, [], []) == Stream.encode(schema, [], %{})
      assert IpcFile.encode(schema, [], []) == IpcFile.encode(schema, [])
    end

    test "invalid options raise where they are given" do
      schema = Arrow.schema([Arrow.field("n", Type.int64())])
      batch = Arrow.record_batch(schema, [Array.from_list(Type.int64(), [1])])

      calls = fn opts ->
        [
          fn -> Stream.encode(schema, [], opts) end,
          fn -> Stream.encode(schema, [], %{}, opts) end,
          fn -> Stream.encode_to_iodata(schema, [], opts) end,
          # Before anything is enumerated.
          fn -> Stream.encode_stream(schema, [], opts) end,
          fn -> Stream.writer(schema, opts) end,
          fn -> Stream.writer(schema, %{}, opts) end,
          fn -> Stream.record_batch_message_frame(batch, opts) end,
          fn -> Stream.dictionary_batch_message_frame(0, hd(batch.columns), nil, opts) end,
          fn -> IpcFile.encode(schema, [], opts) end,
          fn -> IpcFile.encode_to_iodata(schema, [], %{}, opts) end,
          fn -> IpcFile.writer(schema, opts) end
        ]
      end

      for call <- calls.(compression: :gzip) do
        assert_raise ArgumentError, ~r/:compression must be :lz4_frame, :zstd or nil/, call
      end

      for call <- calls.(compression: :lz4_frame, compression_level: :max) do
        assert_raise ArgumentError, ~r/:compression_level must be an integer/, call
      end

      for call <- calls.(compresion: :lz4_frame) do
        assert_raise ArgumentError, ~r/unknown keys \[:compresion\]/, call
      end

      assert_raise ArgumentError, ~r/expected a dictionary registry/, fn ->
        Stream.encode(schema, [], [compression: :lz4_frame], compression: :lz4_frame)
      end

      assert_raise ArgumentError, ~r/expected a dictionary registry/, fn ->
        IpcFile.writer(schema, :lz4_frame)
      end

      # The writers' write_dictionary/4 takes :delta and nothing else:
      # compression belongs to the writer.
      {_head, writer} = Stream.writer(dict_schema())

      assert_raise ArgumentError, fn ->
        Stream.write_dictionary(writer, 0, dictionary(), compression: :lz4_frame)
      end
    end

    defp dict_schema do
      Arrow.schema([
        Arrow.field("d", Type.utf8(), dictionary: Arrow.dictionary_encoding(0, Type.int8()))
      ])
    end

    if @zstd do
      test ":compression_level is the ZSTD level" do
        schema = Arrow.schema([Arrow.field("s", Type.utf8())])
        words = Enum.map(1..20_000, &"#{rem(&1 * 7919, 1000)} bottles of beer on the wall")
        batch = Arrow.record_batch(schema, [Array.from_list(Type.utf8(), words)])

        fast = Stream.encode(schema, [batch], compression: :zstd, compression_level: 1)
        default = Stream.encode(schema, [batch], compression: :zstd)
        small = Stream.encode(schema, [batch], compression: :zstd, compression_level: 19)

        assert byte_size(small) < byte_size(fast)
        assert byte_size(small) < byte_size(default)

        assert Stream.encode(schema, [batch], compression: :zstd, compression_level: nil) ==
                 default

        for binary <- [fast, default, small] do
          assert {:ok, %{batches: [^batch]}} = Stream.decode(binary)
        end

        # LZ4 has no levels; the option is accepted and changes nothing.
        assert Stream.encode(schema, [batch], compression: :lz4_frame, compression_level: 9) ==
                 Stream.encode(schema, [batch], compression: :lz4_frame)
      end
    else
      test ":zstd raises where the option is given on an OTP without :zstd" do
        schema = Arrow.schema([Arrow.field("n", Type.int64())])
        batch = Arrow.record_batch(schema, [Array.from_list(Type.int64(), [1])])

        for call <- [
              fn -> Stream.encode(schema, [], compression: :zstd) end,
              fn -> Stream.encode_stream(schema, [], compression: :zstd) end,
              fn -> Stream.writer(schema, compression: :zstd) end,
              fn -> Stream.record_batch_message_frame(batch, compression: :zstd) end,
              fn -> IpcFile.encode(schema, [], compression: :zstd) end,
              fn -> IpcFile.writer(schema, compression: :zstd) end
            ] do
          assert_raise ArgumentError, ~r/needs the :zstd module of OTP 28 or later/, call
        end
      end
    end
  end
end
