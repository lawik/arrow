# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.Ipc.StreamingTest do
  @moduledoc """
  Delta dictionaries, dictionary replacement in `Stream.decode/2`, the
  lazy stream decoder and encoder, the incremental stream writer, the
  lazy file reader, legacy framing in files, and the cost of feeding the
  incremental decoder small chunks.
  """

  use ExUnit.Case, async: true

  alias Arrow.{Array, Type}
  alias Arrow.Ipc.File, as: IpcFile
  alias Arrow.Ipc.{Metadata, Stream}

  @golden Path.expand("../../golden", __DIR__)

  ## ---------------------------------------------------------------------
  ## Fixtures
  ## ---------------------------------------------------------------------

  defp utf8(strings), do: Array.from_list(Type.utf8(), strings)

  defp dict_schema(index_type \\ Type.int8()) do
    Arrow.schema([
      Arrow.field("d", Type.utf8(), dictionary: Arrow.dictionary_encoding(0, index_type))
    ])
  end

  defp dict_batch(indices, index_type \\ Type.int8()) do
    Arrow.record_batch(dict_schema(index_type), [
      Array.dictionary(0, Array.from_list(index_type, indices))
    ])
  end

  defp plain_schema, do: Arrow.schema([Arrow.field("n", Type.int64())])

  defp plain_batch(numbers),
    do: Arrow.record_batch(plain_schema(), [Array.from_list(Type.int64(), numbers)])

  defp plain_batches, do: [plain_batch([1, 2, 3]), plain_batch([]), plain_batch([4, nil])]

  defp frame(result), do: IO.iodata_to_binary(elem(result, 0))

  defp dictionary_frame(id, values, schema, opts \\ []),
    do: frame(Stream.dictionary_batch_message_frame(id, values, schema, opts))

  defp batch_frame(batch), do: frame(Stream.record_batch_message_frame(batch))

  defp stream(schema, frames),
    do: IO.iodata_to_binary([frame(Stream.schema_message_frame(schema)), frames, Stream.eos()])

  # Every event of a stream, from the incremental decoder.
  defp events(binary, opts \\ []) do
    assert {:ok, events, decoder} = Stream.feed(Stream.decoder(opts), binary)
    assert :ok = Stream.finish(decoder)
    events
  end

  # What every batch holds, read the way the incremental decoder means it
  # to be: against the registry in effect for the batch.
  defp incremental_rows(binary) do
    for {:record_batch, batch, dictionaries} <- events(binary) do
      Enum.map(batch.columns, &Array.to_list(&1, dictionaries))
    end
  end

  # The same, from decode/2: every batch against the one registry.
  defp decoded_rows(binary, opts \\ []) do
    assert {:ok, %{dictionaries: dictionaries, batches: batches}} = Stream.decode(binary, opts)

    for batch <- batches do
      assert Arrow.validate(batch, level: :full, dictionaries: dictionaries) == :ok
      Enum.map(batch.columns, &Array.to_list(&1, dictionaries))
    end
  end

  # {id, isDelta} of the DictionaryBatch messages of a stream in the
  # current framing.
  defp dictionary_messages(<<0xFFFFFFFF::little-32, 0::32, _::binary>>), do: []
  defp dictionary_messages(<<>>), do: []

  defp dictionary_messages(<<0xFFFFFFFF::little-32, len::little-32, rest::binary>>) do
    <<metadata::binary-size(^len), rest::binary>> = rest
    message = Metadata.decode_message(metadata)
    body_length = message.bodyLength
    <<_body::binary-size(^body_length), rest::binary>> = rest

    case message.header do
      {:DictionaryBatch, %{id: id, isDelta: delta?}} -> [{id, delta?} | dictionary_messages(rest)]
      _other -> dictionary_messages(rest)
    end
  end

  # schema, dict0 = [a, b], batch, delta0 = [c, d], batch, delta0 = [e], batch
  defp delta_stream do
    schema = dict_schema()

    stream(schema, [
      dictionary_frame(0, utf8(["a", "b"]), schema),
      batch_frame(dict_batch([0, 1, nil])),
      dictionary_frame(0, utf8(["c", "d"]), schema, delta: true),
      batch_frame(dict_batch([3, 0])),
      dictionary_frame(0, utf8(["e"]), schema, delta: true),
      batch_frame(dict_batch([4, nil, 2]))
    ])
  end

  ## ---------------------------------------------------------------------
  ## Delta dictionaries
  ## ---------------------------------------------------------------------

  describe "delta dictionaries in a stream" do
    test "the frame builder marks the message" do
      assert dictionary_messages(delta_stream()) == [{0, false}, {0, true}, {0, true}]

      assert_raise ArgumentError, ~r/:delta must be a boolean/, fn ->
        Stream.dictionary_batch_message_frame(0, utf8(["a"]), nil, delta: 1)
      end

      assert_raise ArgumentError, fn ->
        Stream.dictionary_batch_message_frame(0, utf8(["a"]), nil, replace: true)
      end
    end

    test "the incremental decoder appends, and every event has the dictionary as of then" do
      assert [
               {:schema, _},
               {:dictionary, 0, first},
               {:record_batch, batch1, registry1},
               {:dictionary, 0, second},
               {:record_batch, batch2, registry2},
               {:dictionary, 0, third},
               {:record_batch, batch3, registry3},
               :end_of_stream
             ] = events(delta_stream(), validate: :full)

      assert Array.to_list(first) == ["a", "b"]
      assert Array.to_list(second) == ["a", "b", "c", "d"]
      assert Array.to_list(third) == ["a", "b", "c", "d", "e"]

      # The registry an earlier event was given is not touched by a later
      # delta.
      assert registry1 == %{0 => first}
      assert registry2 == %{0 => second}
      assert registry3 == %{0 => third}

      assert Array.to_list(hd(batch1.columns), registry1) == ["a", "b", nil]
      assert Array.to_list(hd(batch2.columns), registry2) == ["d", "a"]
      assert Array.to_list(hd(batch3.columns), registry3) == ["e", nil, "c"]

      assert Arrow.validate(third, level: :full) == :ok
    end

    test "any chunking yields the same events" do
      binary = delta_stream()
      whole = events(binary)

      for size <- [1, 7, 64] do
        chunks = for <<chunk::binary-size(^size) <- binary>>, do: chunk
        tail_size = rem(byte_size(binary), size)
        tail = binary_part(binary, byte_size(binary) - tail_size, tail_size)
        assert Enum.to_list(Stream.stream!(chunks ++ [tail])) == whole
      end
    end

    test "decode/2 returns the final dictionary, with the batches as they are" do
      binary = delta_stream()

      assert {:ok, %{dictionaries: %{0 => dictionary}, batches: batches}} =
               Stream.decode(binary, validate: :full)

      assert Array.to_list(dictionary) == ["a", "b", "c", "d", "e"]
      assert batches == for({:record_batch, batch, _} <- events(binary), do: batch)
      assert decoded_rows(binary) == incremental_rows(binary)
    end

    test "a delta with nulls, onto a dictionary without" do
      schema = dict_schema()

      binary =
        stream(schema, [
          dictionary_frame(0, utf8(["a", "b", "c"]), schema),
          dictionary_frame(0, utf8([nil, "e"]), schema, delta: true),
          batch_frame(dict_batch([4, 3, 0]))
        ])

      assert decoded_rows(binary, validate: :full) == [[["e", nil, "a"]]]
    end

    test "a delta for an id without a dictionary is malformed" do
      schema = dict_schema()
      binary = stream(schema, [dictionary_frame(0, utf8(["a"]), schema, delta: true)])

      assert {:error, %Arrow.DecodeError{kind: :malformed, message: message}} =
               Stream.decode(binary)

      assert message =~ "delta DictionaryBatch for id 0"

      assert {:ok, [{:schema, _}], decoder} = Stream.feed(Stream.decoder(), binary)
      assert {:error, %Arrow.DecodeError{kind: :malformed}} = Stream.finish(decoder)
    end

    test "the dictionary a delta adds up to is held to :max_rows" do
      binary = delta_stream()

      assert {:ok, _} = Stream.decode(binary, max_rows: 5)

      assert {:error, %Arrow.DecodeError{kind: :unsupported, message: message}} =
               Stream.decode(binary, max_rows: 4)

      assert message =~ "dictionary 0 grows to 5 values"
    end

    test "copy: true leaves nothing referring to the input" do
      binary = delta_stream()
      assert {:ok, %{dictionaries: %{0 => dictionary}}} = Stream.decode(binary, copy: true)
      # (Not exactly its own size: a small binary may sit in a larger
      # allocation of its own, as on OTP 27.)
      assert :binary.referenced_byte_size(dictionary.values) < byte_size(dictionary.values) + 64
      assert byte_size(binary) > 500
    end

    # A dictionary of `size` values, then `deltas` times a batch and a
    # delta of one value.
    defp many_deltas_stream(size, deltas, index_type) do
      schema = dict_schema(index_type)
      words = fn range -> utf8(Enum.map(range, &"value #{&1}")) end

      stream(schema, [
        dictionary_frame(0, words.(1..size), schema)
        | Enum.flat_map(1..deltas, fn i ->
            [
              batch_frame(dict_batch([0, size + i - 2], index_type)),
              dictionary_frame(0, words.((size + i)..(size + i)), schema, delta: true)
            ]
          end)
      ])
    end

    defp reductions(fun) do
      :erlang.garbage_collect()
      {:reductions, before} = Process.info(self(), :reductions)
      result = fun.()
      {:reductions, after_} = Process.info(self(), :reductions)
      {after_ - before, result}
    end

    test "decode/2 takes a delta for a delta, however many there are" do
      # More deltas onto a larger dictionary than the budget decode/2 has
      # for recognising a replacement that only grew: a delta must not be
      # mistaken for a replacement, which would join the dictionary to
      # itself and move the indices of the batches up.
      binary = many_deltas_stream(20_000, 600, Type.int16())

      assert {:ok, %{dictionaries: %{0 => dictionary}, batches: batches}} =
               Stream.decode(binary, validate: :full)

      assert Array.length(dictionary) == 20_600
      assert Array.at(dictionary, 20_599) == "value 20600"
      assert Arrow.validate(dictionary, level: :full) == :ok
      assert batches == for({:record_batch, batch, _} <- events(binary), do: batch)

      assert Enum.map(batches, &Array.to_list(hd(&1.columns).indices)) ==
               for(i <- 1..600, do: [0, 20_000 + i - 2])
    end

    test "decode/2 joins a dictionary and its deltas once: the cost is linear in the deltas" do
      {few, {:ok, _}} =
        reductions(fn -> Stream.decode(many_deltas_stream(50_000, 100, Type.int32())) end)

      {many, {:ok, payload}} =
        reductions(fn -> Stream.decode(many_deltas_stream(50_000, 800, Type.int32())) end)

      assert Array.length(payload.dictionaries[0]) == 50_800
      # Eight times the messages. Joining 50,000 values at every delta
      # would add some 100,000 reductions for each of them.
      assert many < few * 12, "#{few} reductions for 100 deltas, #{many} for 800"
      assert many < 800 * 20_000
    end

    test "a delta to a dictionary whose values hold a dictionary column" do
      inner =
        Arrow.field("item", Type.utf8(), dictionary: Arrow.dictionary_encoding(1, Type.int8()))

      schema =
        Arrow.schema([
          Arrow.field("l", Type.list(),
            children: [inner],
            dictionary: Arrow.dictionary_encoding(0, Type.int8())
          )
        ])

      lists = fn sizes, indices ->
        Array.new(Type.list(),
          length: length(sizes),
          offsets: Arrow.Buffer.pack_int32_offsets(sizes),
          values: Array.dictionary(1, Array.from_list(Type.int8(), indices))
        )
      end

      batch = fn indices ->
        Arrow.record_batch(schema, [Array.dictionary(0, Array.from_list(Type.int8(), indices))])
      end

      binary =
        stream(schema, [
          dictionary_frame(1, utf8(["a", "b"]), schema),
          dictionary_frame(0, lists.([2, 1], [0, 1, 0]), schema),
          batch_frame(batch.([1, 0])),
          dictionary_frame(0, lists.([1], [1]), schema, delta: true),
          batch_frame(batch.([2, 0]))
        ])

      expected = [[[["a"], ["a", "b"]]], [[["b"], ["a", "b"]]]]
      assert incremental_rows(binary) == expected
      assert decoded_rows(binary, validate: :full) == expected

      # The batches are as they are in the stream: nothing was moved.
      assert {:ok, %{batches: batches, dictionaries: %{0 => outer}}} = Stream.decode(binary)
      assert batches == [batch.([1, 0]), batch.([2, 0])]
      assert Array.length(outer) == 3
    end

    test "decode/2 at the :full level checks indices against the dictionary as of the batch" do
      schema = dict_schema()

      binary =
        stream(schema, [
          dictionary_frame(0, utf8(["a", "b"]), schema),
          # Index 2 only exists after the delta.
          batch_frame(dict_batch([2])),
          dictionary_frame(0, utf8(["c"]), schema, delta: true),
          batch_frame(dict_batch([2]))
        ])

      assert {:ok, _} = Stream.decode(binary)

      assert {:error, %Arrow.DecodeError{kind: :malformed, message: message}} =
               Stream.decode(binary, validate: :full)

      assert message =~ "dictionary index 2 at slot 0 is out of bounds"
    end

    test "pyarrow's delta stream (emit_dictionary_deltas) reads as its batches" do
      binary = File.read!(Path.join(@golden, "dictionary_delta.stream"))

      assert [{id, false}, {id, true}, {id, true}] = dictionary_messages(binary)

      expected = [[["a", "b", nil, "a"]], [["c", "a", "d"]], [["e", nil, "b"]]]
      assert incremental_rows(binary) == expected
      assert decoded_rows(binary, validate: :full) == expected

      assert {:ok, %{dictionaries: dictionaries}} = Stream.decode(binary)
      assert Array.to_list(dictionaries[id]) == ["a", "b", "c", "d", "e"]
    end
  end

  describe "delta dictionaries in a file" do
    defp delta_file do
      {head, writer} = IpcFile.writer(dict_schema(), %{0 => utf8(["a", "b"])})
      {batch1, writer} = IpcFile.write_batch(writer, dict_batch([0, 1, nil]))
      {delta1, writer} = IpcFile.write_dictionary(writer, 0, utf8(["c", "d"]), delta: true)
      {batch2, writer} = IpcFile.write_batch(writer, dict_batch([3, 0]))
      {delta2, writer} = IpcFile.write_dictionary(writer, 0, utf8(["e"]), delta: true)
      {batch3, writer} = IpcFile.write_batch(writer, dict_batch([4, nil, 2]))
      IO.iodata_to_binary([head, batch1, delta1, batch2, delta2, batch3, IpcFile.finish(writer)])
    end

    test "the writer takes deltas between batches, and the readers put them together" do
      binary = delta_file()

      assert {:ok, %{dictionaries: %{0 => dictionary}, batches: batches}} =
               IpcFile.decode(binary, validate: :full)

      assert Array.to_list(dictionary) == ["a", "b", "c", "d", "e"]

      assert Enum.map(batches, &Array.to_list(hd(&1.columns), %{0 => dictionary})) ==
               [["a", "b", nil], ["d", "a"], ["e", nil, "c"]]

      assert {:ok, reader} = IpcFile.reader(binary, validate: :full)
      assert {:ok, %{0 => ^dictionary}} = IpcFile.read_dictionaries(reader)
      assert {:ok, batch} = IpcFile.read_batch(reader, 2)
      assert Array.to_list(hd(batch.columns), %{0 => dictionary}) == ["e", nil, "c"]
    end

    test "the unfinished file is a stream with the same deltas" do
      binary = delta_file()
      assert incremental_rows(binary_part(binary, 8, byte_size(binary) - 8 - 300)) != []

      {head, writer} = IpcFile.writer(dict_schema(), %{0 => utf8(["a"])})
      {delta, writer} = IpcFile.write_dictionary(writer, 0, utf8(["b"]), delta: true)
      {batch, _writer} = IpcFile.write_batch(writer, dict_batch([1, 0]))
      <<"ARROW1", 0, 0, rest::binary>> = IO.iodata_to_binary([head, delta, batch])
      assert incremental_rows(rest) == [[["b", "a"]]]
    end

    test "a delta before its dictionary, and a second dictionary, are refused by the writer" do
      {_head, writer} = IpcFile.writer(dict_schema())

      assert_raise ArgumentError, ~r/delta for dictionary 0.*not been written/, fn ->
        IpcFile.write_dictionary(writer, 0, utf8(["a"]), delta: true)
      end

      {_bytes, writer} = IpcFile.write_dictionary(writer, 0, utf8(["a"]))

      assert_raise ArgumentError, ~r/does not allow replacing.*delta: true/, fn ->
        IpcFile.write_dictionary(writer, 0, utf8(["b"]))
      end

      assert_raise ArgumentError, ~r/cannot encode/, fn ->
        IpcFile.write_dictionary(writer, 0, Array.from_list(Type.int32(), [1]), delta: true)
      end
    end

    # A file put together by hand, to list Blocks the writer would not.
    defp file_with_dictionaries(frames, blocks_of) do
      schema_frame = frame(Stream.schema_message_frame(dict_schema()))

      {blocks, _offset} =
        Enum.map_reduce(frames, 8 + byte_size(schema_frame), fn {bytes, meta_len}, offset ->
          block = %{
            offset: offset,
            metaDataLength: meta_len,
            bodyLength: byte_size(bytes) - meta_len
          }

          {block, offset + byte_size(bytes)}
        end)

      footer = Metadata.encode_footer(dict_schema(), blocks_of.(blocks), [])

      IO.iodata_to_binary([
        "ARROW1\0\0",
        schema_frame,
        Enum.map(frames, &elem(&1, 0)),
        Stream.eos(),
        footer,
        <<byte_size(footer)::little-32>>,
        "ARROW1"
      ])
    end

    defp sized_frame(values, opts) do
      {iodata, meta_len, _body_len} =
        Stream.dictionary_batch_message_frame(0, values, dict_schema(), opts)

      {IO.iodata_to_binary(iodata), meta_len}
    end

    test "a delta without a dictionary before it is malformed" do
      frames = [sized_frame(utf8(["a"]), delta: true)]

      assert {:error, %Arrow.DecodeError{kind: :malformed, message: message}} =
               IpcFile.decode(file_with_dictionaries(frames, & &1))

      assert message =~ "delta DictionaryBatch for id 0"
    end

    test "a Block listed twice is read once, so a delta cannot be multiplied" do
      frames = [sized_frame(utf8(["a"]), []), sized_frame(utf8(["b"]), delta: true)]

      binary =
        file_with_dictionaries(frames, fn [first, delta] ->
          [first | List.duplicate(delta, 1000)]
        end)

      assert {:ok, %{dictionaries: %{0 => dictionary}}} = IpcFile.decode(binary)
      assert Array.to_list(dictionary) == ["a", "b"]
    end

    test "dictionary Blocks that overlap are malformed" do
      frames = [sized_frame(utf8(["a"]), []), sized_frame(utf8(["b"]), delta: true)]

      binary =
        file_with_dictionaries(frames, fn [first, delta] ->
          [first, delta, %{delta | offset: delta.offset - 8}]
        end)

      assert {:error, %Arrow.DecodeError{kind: :malformed, message: message}} =
               IpcFile.decode(binary)

      assert message =~ "overlap"
    end

    # The file with the Blocks of its record batches rewritten.
    defp with_batch_blocks(file, blocks_of) do
      <<footer_length::little-signed-32, "ARROW1">> = binary_part(file, byte_size(file) - 10, 10)
      data = binary_part(file, 0, byte_size(file) - 10 - footer_length)
      footer = Metadata.decode_footer(binary_part(file, byte_size(data), footer_length))

      new_footer =
        Metadata.encode_footer(footer.schema, footer.dictionaries, blocks_of.(footer.batches))

      IO.iodata_to_binary([data, new_footer, <<byte_size(new_footer)::little-32>>, "ARROW1"])
    end

    test "record batch Blocks that repeat or overlap are malformed" do
      file = IpcFile.encode(plain_schema(), plain_batches())
      assert {:ok, _} = IpcFile.decode(with_batch_blocks(file, & &1))
      assert {:ok, _} = IpcFile.decode(with_batch_blocks(file, &Enum.reverse/1))

      # 24 bytes of footer for each time a batch is to be decoded again
      # (and, were it compressed, decompressed again).
      repeated = with_batch_blocks(file, fn [first | _] -> List.duplicate(first, 5000) end)

      overlapping =
        with_batch_blocks(file, fn [first, second, third] ->
          [first, %{second | offset: second.offset - 8}, third]
        end)

      for binary <- [repeated, overlapping] do
        assert {:error, %Arrow.DecodeError{kind: :malformed, message: message}} =
                 IpcFile.decode(binary)

        assert message =~ "record batch Blocks of the file overlap"
        assert {:error, %Arrow.DecodeError{kind: :malformed}} = IpcFile.reader(binary)
      end
    end

    test "validate: :full checks dictionary columns inside the values of a dictionary" do
      inner =
        Arrow.field("item", Type.utf8(), dictionary: Arrow.dictionary_encoding(1, Type.int8()))

      schema =
        Arrow.schema([
          Arrow.field("l", Type.list(),
            children: [inner],
            dictionary: Arrow.dictionary_encoding(0, Type.int8())
          )
        ])

      lists = fn index ->
        Array.new(Type.list(),
          length: 1,
          offsets: Arrow.Buffer.pack_int32_offsets([1]),
          values: Array.dictionary(1, Array.from_list(Type.int8(), [index]))
        )
      end

      batch = Arrow.record_batch(schema, [Array.dictionary(0, Array.from_list(Type.int8(), [0]))])

      file = fn index ->
        IpcFile.encode(schema, [batch], %{0 => lists.(index), 1 => utf8(["a"])})
      end

      assert {:ok, _} = IpcFile.decode(file.(0), validate: :full)
      # Index 99 into a dictionary of one value.
      assert {:ok, _} = IpcFile.decode(file.(99))

      assert {:error, %Arrow.DecodeError{kind: :malformed, message: message}} =
               IpcFile.decode(file.(99), validate: :full)

      assert message =~ "dictionary 0: list child: dictionary index 99 at slot 0 is out of bounds"

      assert {:ok, reader} = IpcFile.reader(file.(99), validate: :full)
      assert {:error, %Arrow.DecodeError{kind: :malformed}} = IpcFile.read_dictionaries(reader)
      assert {:error, %Arrow.DecodeError{kind: :malformed}} = IpcFile.read_batch(reader, 0)
      assert_raise Arrow.DecodeError, fn -> Enum.to_list(IpcFile.stream!(reader)) end

      # The stream decoders have the registry when they read the values.
      stream = Stream.encode(schema, [batch], %{0 => lists.(99), 1 => utf8(["a"])})

      assert {:error, %Arrow.DecodeError{kind: :malformed}} =
               Stream.decode(stream, validate: :full)
    end

    test "pyarrow's file with deltas between the batches" do
      binary = File.read!(Path.join(@golden, "dictionary_delta.arrow"))

      assert {:ok, %{dictionaries: dictionaries, batches: batches}} =
               IpcFile.decode(binary, validate: :full)

      assert [{_id, dictionary}] = Map.to_list(dictionaries)
      assert Array.to_list(dictionary) == ["a", "b", "c", "d", "e"]

      assert Enum.map(batches, &Array.to_list(hd(&1.columns), dictionaries)) ==
               [["a", "b", nil, "a"], ["c", "a", "d"], ["e", nil, "b"]]
    end
  end

  ## ---------------------------------------------------------------------
  ## Dictionary replacement in decode/2
  ## ---------------------------------------------------------------------

  describe "dictionary replacement in Stream.decode/2" do
    test "the registry is old ++ new and the later batches are renumbered" do
      schema = dict_schema()

      binary =
        stream(schema, [
          dictionary_frame(0, utf8(["a", "b"]), schema),
          batch_frame(dict_batch([0, 1, nil])),
          dictionary_frame(0, utf8(["X", "Y", "Z"]), schema),
          batch_frame(dict_batch([2, nil, 0])),
          batch_frame(dict_batch([1]))
        ])

      assert {:ok, %{schema: ^schema, dictionaries: %{0 => dictionary}, batches: batches}} =
               Stream.decode(binary, validate: :full)

      assert Array.to_list(dictionary) == ["a", "b", "X", "Y", "Z"]

      assert [
               %{columns: [%{dictionary_id: 0, indices: first}]},
               %{columns: [%{dictionary_id: 0, indices: second}]},
               %{columns: [%{dictionary_id: 0, indices: third}]}
             ] = batches

      assert Array.to_list(first) == [0, 1, nil]
      # Nulls stay nulls, with the null count and the bitmap they had.
      assert Array.to_list(second) == [4, nil, 2]
      assert %{null_count: 1, validity: <<0b101>>, type: %{bit_width: 8}} = second
      assert Array.to_list(third) == [3]

      assert decoded_rows(binary) == [[["a", "b", nil]], [["Z", nil, "X"]], [["Y"]]]
      assert decoded_rows(binary) == incremental_rows(binary)
    end

    test "a dictionary that only grew is used as it is, unshifted" do
      schema = dict_schema()

      binary =
        stream(schema, [
          dictionary_frame(0, utf8(["a", "b"]), schema),
          batch_frame(dict_batch([1, 0])),
          dictionary_frame(0, utf8(["a", "b", "c"]), schema),
          batch_frame(dict_batch([2, 0]))
        ])

      assert {:ok, %{dictionaries: %{0 => dictionary}, batches: batches}} = Stream.decode(binary)
      assert Array.to_list(dictionary) == ["a", "b", "c"]
      assert batches == for({:record_batch, batch, _} <- events(binary), do: batch)
      assert decoded_rows(binary) == [[["b", "a"]], [["c", "a"]]]
    end

    test "growing is judged by value: other bytes under a null do not count" do
      schema = dict_schema()
      old = utf8(["a", nil, "c"])
      # The same values, but the null slot spans bytes of its own.
      new = %{
        utf8(["a", "junk", "c", "d"])
        | null_count: 1,
          validity: <<0b1101>>
      }

      binary =
        stream(schema, [
          dictionary_frame(0, old, schema),
          batch_frame(dict_batch([2])),
          dictionary_frame(0, new, schema),
          batch_frame(dict_batch([3, 1]))
        ])

      assert {:ok, %{dictionaries: %{0 => dictionary}}} = Stream.decode(binary)
      assert Array.to_list(dictionary) == ["a", nil, "c", "d"]
      assert decoded_rows(binary) == [[["c"]], [["d", nil]]]
    end

    test "several replacements, some growing and some not" do
      schema = dict_schema()

      binary =
        stream(schema, [
          dictionary_frame(0, utf8(["a"]), schema),
          batch_frame(dict_batch([0])),
          dictionary_frame(0, utf8(["b", "c"]), schema),
          batch_frame(dict_batch([1, 0])),
          # Grows the dictionary in effect, which starts at 1.
          dictionary_frame(0, utf8(["b", "c", "d"]), schema),
          batch_frame(dict_batch([2, 0])),
          dictionary_frame(0, utf8(["e"]), schema),
          batch_frame(dict_batch([0, nil])),
          # Sent again, unchanged.
          dictionary_frame(0, utf8(["e"]), schema),
          batch_frame(dict_batch([0]))
        ])

      assert {:ok, %{dictionaries: %{0 => dictionary}}} = Stream.decode(binary, validate: :full)
      assert Array.to_list(dictionary) == ["a", "b", "c", "d", "e"]

      assert decoded_rows(binary) ==
               [[["a"]], [["c", "b"]], [["d", "b"]], [["e", nil]], [["e"]]]

      assert decoded_rows(binary) == incremental_rows(binary)
    end

    test "dictionary columns inside struct, list and map children are renumbered" do
      encoding = fn id -> Arrow.dictionary_encoding(id, Type.int16()) end
      tag = Arrow.field("tag", Type.utf8(), dictionary: encoding.(0))
      item = Arrow.field("item", Type.utf8(), dictionary: encoding.(0))
      key = Arrow.field("key", Type.utf8(), nullable: false)
      value = Arrow.field("value", Type.utf8(), dictionary: encoding.(1))
      entries = Arrow.field("entries", Type.struct(), nullable: false, children: [key, value])

      schema =
        Arrow.schema([
          Arrow.field("s", Type.struct(), children: [Arrow.field("n", Type.int32()), tag]),
          Arrow.field("l", Type.list(), children: [item]),
          Arrow.field("m", Type.map(), children: [entries]),
          Arrow.field("plain", Type.utf8(), dictionary: encoding.(1))
        ])

      indices = fn id, values -> Array.dictionary(id, Array.from_list(Type.int16(), values)) end

      batch = fn tags, items, map_values, plain ->
        n = length(tags)

        Arrow.record_batch(schema, [
          Array.new(Type.struct(),
            length: n,
            children: [Array.from_list(Type.int32(), Enum.to_list(1..n)), indices.(0, tags)]
          ),
          Array.new(Type.list(),
            length: n,
            offsets: Arrow.Buffer.pack_int32_offsets(Enum.map(items, &length/1)),
            values: indices.(0, List.flatten(items))
          ),
          Array.new(Type.map(),
            length: n,
            offsets: Arrow.Buffer.pack_int32_offsets(Enum.map(map_values, &length/1)),
            values:
              Array.new(Type.struct(),
                length: length(List.flatten(map_values)),
                children: [
                  utf8(Enum.map(List.flatten(map_values), fn _ -> "k" end)),
                  indices.(1, List.flatten(map_values))
                ]
              )
          ),
          indices.(1, plain)
        ])
      end

      binary =
        stream(schema, [
          dictionary_frame(0, utf8(["a", "b"]), schema),
          dictionary_frame(1, utf8(["p", "q", "r"]), schema),
          batch_frame(batch.([0, nil], [[1, 0], []], [[2], [0, nil]], [1, 2])),
          dictionary_frame(0, utf8(["c", "d"]), schema),
          batch_frame(batch.([1, 0], [[], [nil, 1]], [[1, 1], []], [0, nil])),
          dictionary_frame(1, utf8(["s"]), schema),
          batch_frame(batch.([nil, 1], [[0], [0]], [[0], [nil]], [0, 0]))
        ])

      assert {:ok, %{dictionaries: dictionaries}} = Stream.decode(binary, validate: :full)
      assert Array.to_list(dictionaries[0]) == ["a", "b", "c", "d"]
      assert Array.to_list(dictionaries[1]) == ["p", "q", "r", "s"]

      assert [[[_, "d"], [_, "c"]], [[], [nil, "d"]], [[{"k", "q"}, {"k", "q"}], []], ["p", nil]] =
               Enum.at(decoded_rows(binary), 1)

      assert decoded_rows(binary) == incremental_rows(binary)
    end

    test "fields that share a dictionary are each renumbered in their own index type" do
      schema =
        Arrow.schema([
          Arrow.field("a", Type.utf8(), dictionary: Arrow.dictionary_encoding(0, Type.uint8())),
          Arrow.field("b", Type.utf8(), dictionary: Arrow.dictionary_encoding(0, Type.int64()))
        ])

      batch = fn a, b ->
        Arrow.record_batch(schema, [
          Array.dictionary(0, Array.from_list(Type.uint8(), a)),
          Array.dictionary(0, Array.from_list(Type.int64(), b))
        ])
      end

      old = for i <- 1..200, do: "old #{i}"
      new = for i <- 1..56, do: "new #{i}"

      binary =
        stream(schema, [
          dictionary_frame(0, utf8(old), schema),
          batch_frame(batch.([199, 0], [1, nil])),
          dictionary_frame(0, utf8(new), schema),
          # 55 + 200 is the largest index a uint8 holds.
          batch_frame(batch.([55, nil], [0, 55]))
        ])

      assert decoded_rows(binary, validate: :full) ==
               [[["old 200", "old 1"], ["old 2", nil]], [["new 56", nil], ["new 1", "new 56"]]]
    end

    test "an index that does not fit its type once shifted is unsupported" do
      schema = dict_schema()
      old = for i <- 1..100, do: "old #{i}"

      stream_with = fn new_indices ->
        stream(schema, [
          dictionary_frame(0, utf8(old), schema),
          batch_frame(dict_batch([99])),
          dictionary_frame(0, utf8(["x", "y", "z"] ++ List.duplicate("w", 40)), schema),
          batch_frame(dict_batch(new_indices))
        ])
      end

      # 27 + 100 = 127 fits an int8, and a null slot is not looked at.
      assert [_, [["w", nil]]] = decoded_rows(stream_with.([27, nil]))

      binary = stream_with.([27, 28])

      assert {:error, %Arrow.DecodeError{kind: :unsupported, message: message}} =
               Stream.decode(binary)

      assert message =~ "dictionary 0 is replaced after record batches"
      assert message =~ "index 28 moved up by 100 does not fit"
      assert message =~ "incremental decoder"
      assert_raise Arrow.DecodeError, ~r/replaced/, fn -> Stream.decode!(binary) end

      # The incremental decoder reads it.
      assert [[["old 100"]], [["w", "w"]]] = incremental_rows(binary)
    end

    test "a replaced dictionary that another dictionary's values refer to is unsupported" do
      inner =
        Arrow.field("item", Type.utf8(), dictionary: Arrow.dictionary_encoding(1, Type.int8()))

      schema =
        Arrow.schema([
          Arrow.field("l", Type.list(),
            children: [inner],
            dictionary: Arrow.dictionary_encoding(0, Type.int8())
          )
        ])

      lists =
        Array.new(Type.list(),
          length: 2,
          offsets: Arrow.Buffer.pack_int32_offsets([2, 1]),
          values: Array.dictionary(1, Array.from_list(Type.int8(), [0, 1, 0]))
        )

      batch =
        Arrow.record_batch(schema, [Array.dictionary(0, Array.from_list(Type.int8(), [1, 0]))])

      frames = fn second_inner ->
        [
          dictionary_frame(1, utf8(["a", "b"]), schema),
          dictionary_frame(0, lists, schema),
          batch_frame(batch),
          dictionary_frame(1, utf8(second_inner), schema),
          batch_frame(batch)
        ]
      end

      # Growing is fine: what the outer dictionary refers to is unchanged.
      grown = stream(schema, frames.(["a", "b", "c"]))

      assert decoded_rows(grown, validate: :full) == [
               [[["a"], ["a", "b"]]],
               [[["a"], ["a", "b"]]]
             ]

      replaced = stream(schema, frames.(["x", "y"]))

      assert {:error, %Arrow.DecodeError{kind: :unsupported, message: message}} =
               Stream.decode(replaced)

      assert message =~ "dictionary 1, which the values of another dictionary refer to"
      assert incremental_rows(replaced) == [[[["a"], ["a", "b"]]], [[["x"], ["x", "y"]]]]

      # The outer one can be replaced: it is batches that refer to it.
      outer =
        stream(schema, [
          dictionary_frame(1, utf8(["a", "b"]), schema),
          dictionary_frame(0, lists, schema),
          batch_frame(batch),
          dictionary_frame(0, Array.slice(lists, 1, 1), schema),
          batch_frame(
            Arrow.record_batch(schema, [Array.dictionary(0, Array.from_list(Type.int8(), [0]))])
          )
        ])

      assert decoded_rows(outer, validate: :full) == [[[["a"], ["a", "b"]]], [[["a"]]]]
      assert decoded_rows(outer) == incremental_rows(outer)
    end

    test "every batch reads the same as from the incremental decoder, for generated streams" do
      for seed <- 1..40 do
        binary = generated_replacement_stream(seed)
        assert decoded_rows(binary, validate: :full) == incremental_rows(binary), "seed #{seed}"
      end
    end

    test "pyarrow's replacement stream" do
      binary = File.read!(Path.join(@golden, "dictionary_replacement.stream"))

      assert [{id, false}, {id, false}, {id, false}] = dictionary_messages(binary)

      expected = [[["a", "b", nil]], [["y", "x"]], [["x", "z", nil, "y"]]]
      assert incremental_rows(binary) == expected
      assert decoded_rows(binary, validate: :full) == expected

      # The third dictionary grew out of the second.
      assert {:ok, %{dictionaries: dictionaries}} = Stream.decode(binary)
      assert Array.to_list(dictionaries[id]) == ["a", "b", "x", "y", "z"]
    end

    test "dictionaries of billions of rows that no buffer stands behind cost nothing" do
      rows = 2_000_000_000

      schema =
        Arrow.schema([
          Arrow.field("d", Type.null(), dictionary: Arrow.dictionary_encoding(0, Type.int64()))
        ])

      batch = fn index ->
        Arrow.record_batch(schema, [Array.dictionary(0, Array.from_list(Type.int64(), [index]))])
      end

      binary =
        stream(schema, [
          dictionary_frame(0, Array.null(rows), schema),
          batch_frame(batch.(rows - 1)),
          dictionary_frame(0, Array.null(rows + 1), schema),
          batch_frame(batch.(rows))
        ])

      {cost, result} = reductions(fn -> Stream.decode(binary, max_rows: :infinity) end)

      assert {:ok, %{dictionaries: %{0 => dictionary}, batches: [_, second]}} = result
      # Too long to compare: joined, not recognised as having grown.
      assert dictionary == Array.null(2 * rows + 1)
      assert Array.to_list(hd(second.columns).indices) == [2 * rows]
      # Nothing walks the rows: that would be billions of reductions.
      assert cost < 100_000, "#{cost} reductions"

      # With the default :max_rows the joined dictionary is refused.
      assert {:error, %Arrow.DecodeError{kind: :unsupported}} =
               Stream.decode(binary, max_rows: rows + 1)
    end
  end

  # A stream over one int8-indexed dictionary that is defined, replaced,
  # grown and sent again between batches, as the seed has it.
  defp generated_replacement_stream(seed) do
    schema = dict_schema()
    rand = fn n, salt -> :erlang.phash2({seed, salt}, n) end

    {frames, _dictionary} =
      Enum.flat_map_reduce(1..(3 + rand.(6, :steps)), nil, fn step, dictionary ->
        size = 1 + rand.(5, {:size, step})

        new =
          case {dictionary, rand.(4, {:kind, step})} do
            {nil, _} -> for i <- 1..size, do: "s#{step}-#{i}"
            {dictionary, 0} -> dictionary
            {dictionary, 1} -> dictionary ++ for(i <- 1..size, do: "s#{step}+#{i}")
            {_dictionary, _} -> for i <- 1..size, do: if(i == 2, do: nil, else: "s#{step}-#{i}")
          end

        indices =
          for i <- 0..rand.(6, {:rows, step})//1 do
            if rand.(5, {:null, step, i}) == 0,
              do: nil,
              else: rand.(length(new), {:index, step, i})
          end

        dictionary_frames =
          if new == dictionary and rand.(2, {:resend, step}) == 0,
            do: [],
            else: [dictionary_frame(0, utf8(new), schema)]

        {dictionary_frames ++ [batch_frame(dict_batch(indices))], new}
      end)

    stream(schema, frames)
  end

  ## ---------------------------------------------------------------------
  ## The lazy decoder
  ## ---------------------------------------------------------------------

  describe "Stream.stream!/2" do
    # An enumerable that reports every chunk it is asked for.
    defp reporting(chunks) do
      test = self()

      Elixir.Stream.resource(
        fn -> chunks end,
        fn
          [] ->
            {:halt, []}

          [chunk | rest] ->
            send(test, {:pulled, byte_size(chunk)})
            {[chunk], rest}
        end,
        fn _ -> send(test, :closed) end
      )
    end

    defp pulls do
      receive do
        {:pulled, size} -> [size | pulls()]
      after
        0 -> []
      end
    end

    defp chunked(binary, size) do
      case binary do
        <<chunk::binary-size(^size), rest::binary>> -> [chunk | chunked(rest, size)]
        <<>> -> []
        rest -> [rest]
      end
    end

    test "yields the events of feed/2, from any enumerable of binaries" do
      binary = Stream.encode(plain_schema(), plain_batches())
      expected = events(binary)

      assert [{:schema, _}, {:record_batch, _, _}, _, _, :end_of_stream] = expected
      assert Enum.to_list(Stream.stream!([binary])) == expected
      assert Enum.to_list(Stream.stream!(chunked(binary, 1))) == expected
      assert Enum.to_list(Stream.stream!(chunked(binary, 100))) == expected
      assert Enum.to_list(Stream.stream!(reporting(chunked(binary, 33)))) == expected
      assert Enum.to_list(Stream.stream!(["", binary, ""])) == expected
    end

    @tag :tmp_dir
    test "reads a file through File.stream!/2", %{tmp_dir: tmp} do
      path = Path.join(tmp, "plain.arrows")
      File.write!(path, Stream.encode(plain_schema(), plain_batches()))

      batches =
        path
        |> File.stream!(64)
        |> Stream.stream!(validate: :full, copy: true)
        |> Elixir.Stream.flat_map(fn
          {:record_batch, batch, %{}} -> [batch]
          _other -> []
        end)
        |> Enum.to_list()

      assert batches == plain_batches()
    end

    test "is lazy: chunks are pulled as events are asked for" do
      binary = Stream.encode(plain_schema(), plain_batches())
      chunks = chunked(binary, 16)
      {schema_frame, schema_size} = Stream.schema_message_frame(plain_schema())
      assert byte_size(IO.iodata_to_binary(schema_frame)) == schema_size

      lazy = Stream.stream!(reporting(chunks))
      assert pulls() == []

      assert [{:schema, _}] = Enum.take(lazy, 1)
      # No more than the chunks that hold the schema message.
      assert length(pulls()) == ceil(schema_size / 16)
      assert_received :closed
    end

    test "does not ask for more once the end-of-stream marker has been read" do
      binary = Stream.encode(plain_schema(), plain_batches())
      test = self()

      # A source that would block (here: fail the test) if it were asked
      # for anything after the stream's last byte.
      source =
        Elixir.Stream.resource(
          fn -> chunked(binary, 40) end,
          fn
            [] -> flunk("pulled past the end of the stream")
            [chunk | rest] -> {[chunk], rest}
          end,
          fn _ -> send(test, :closed) end
        )

      assert List.last(Enum.to_list(Stream.stream!(source))) == :end_of_stream
      assert_received :closed
    end

    test "raises on a bad stream without asking for more, once its events are out" do
      binary = Stream.encode(plain_schema(), plain_batches())
      {_frame, schema_size} = Stream.schema_message_frame(plain_schema())
      <<head::binary-size(^schema_size), _marker::32, rest::binary>> = binary
      bad = head <> <<0xFFFFFFF0::little-32>> <> rest
      test = self()

      # The first chunk holds the schema and the damage. A source that
      # blocks after it (a socket whose peer went quiet) must not be
      # waited for.
      source =
        Elixir.Stream.resource(
          fn -> [bad] end,
          fn
            [] -> flunk("pulled another chunk after the bad one")
            [chunk | rest] -> {[chunk], rest}
          end,
          fn _ -> send(test, :closed) end
        )

      assert_raise Arrow.DecodeError, ~r/negative message metadata length/, fn ->
        source |> Stream.stream!() |> Enum.each(&send(test, {:event, &1}))
      end

      assert_received {:event, {:schema, _}}
      refute_received {:event, _}
      assert_received :closed
    end

    test "a stream that ends without the marker ends the enumerable" do
      binary = Stream.encode(plain_schema(), plain_batches())
      without = binary_part(binary, 0, byte_size(binary) - 8)

      assert Enum.to_list(Stream.stream!(chunked(without, 50))) ==
               events(binary) -- [:end_of_stream]
    end

    test "raises on a truncated stream, after the events before the truncation" do
      binary = Stream.encode(plain_schema(), plain_batches())
      truncated = binary_part(binary, 0, byte_size(binary) - 20)
      test = self()

      error =
        assert_raise Arrow.DecodeError, ~r/truncated stream/, fn ->
          truncated
          |> chunked(64)
          |> Stream.stream!()
          |> Enum.each(&send(test, {:event, &1}))
        end

      assert error.kind == :malformed
      assert_received {:event, {:schema, _}}
      assert_received {:event, {:record_batch, %{length: 3}, _}}
      assert_received {:event, {:record_batch, %{length: 0}, _}}
      refute_received {:event, _}
    end

    test "raises on a bad stream, after the events before the damage" do
      binary = Stream.encode(plain_schema(), plain_batches())
      {_frame, schema_size} = Stream.schema_message_frame(plain_schema())
      <<head::binary-size(^schema_size), _marker::32, rest::binary>> = binary
      bad = head <> <<0xFFFFFFF0::little-32>> <> rest
      test = self()

      for chunks <- [[bad], chunked(bad, 10)] do
        assert_raise Arrow.DecodeError, ~r/negative message metadata length/, fn ->
          chunks |> Stream.stream!() |> Enum.each(&send(test, {:event, &1}))
        end

        assert_received {:event, {:schema, _}}
        refute_received {:event, _}
      end

      assert_raise Arrow.DecodeError, ~r/before Schema/, fn ->
        Enum.to_list(Stream.stream!([]))
      end

      assert_raise Arrow.DecodeError, ~r/max_message_size/, fn ->
        Enum.to_list(Stream.stream!([binary], max_message_size: 64))
      end
    end

    test "invalid options raise when the stream is made" do
      assert_raise ArgumentError, fn -> Stream.stream!([], validate: :maybe) end
      assert_raise ArgumentError, fn -> Stream.stream!([], chunk_size: 1) end
    end

    test "can be enumerated more than once" do
      binary = Stream.encode(plain_schema(), plain_batches())
      lazy = Stream.stream!(chunked(binary, 30))
      assert Enum.to_list(lazy) == Enum.to_list(lazy)
      assert Enum.count(lazy) == 5
    end
  end

  ## ---------------------------------------------------------------------
  ## The lazy encoder
  ## ---------------------------------------------------------------------

  describe "Stream.encode_stream/3" do
    test "yields the frames of encode_to_iodata/3, one element each" do
      frames = Stream.encode_stream(plain_schema(), plain_batches())

      assert [schema_frame, batch1, _batch2, _batch3, eos] = Enum.to_list(frames)

      assert IO.iodata_to_binary(schema_frame) ==
               frame(Stream.schema_message_frame(plain_schema()))

      assert IO.iodata_to_binary(batch1) == batch_frame(hd(plain_batches()))
      assert eos == Stream.eos()

      assert IO.iodata_to_binary(Enum.to_list(frames)) ==
               Stream.encode(plain_schema(), plain_batches())

      dictionaries = %{0 => utf8(["a", "b"])}
      batches = [dict_batch([0, 1]), dict_batch([1])]

      assert [_schema, _dictionary, _, _, _eos] =
               frames = Enum.to_list(Stream.encode_stream(dict_schema(), batches, dictionaries))

      assert IO.iodata_to_binary(frames) == Stream.encode(dict_schema(), batches, dictionaries)
    end

    test "pulls a batch when its frame is asked for" do
      test = self()

      batches =
        Elixir.Stream.map(plain_batches(), fn batch ->
          send(test, {:built, batch.length})
          batch
        end)

      frames = Stream.encode_stream(plain_schema(), batches)
      refute_received {:built, _}

      assert [_schema] = Enum.take(frames, 1)
      refute_received {:built, _}

      assert [_schema, _batch] = Enum.take(frames, 2)
      assert_received {:built, 3}
      refute_received {:built, _}
    end

    @tag :tmp_dir
    test "writes into a File.stream!/1, and to anything that takes iodata", %{tmp_dir: tmp} do
      path = Path.join(tmp, "out.arrows")

      # An endless source of batches, of which the stream takes a few.
      batches =
        1
        |> Elixir.Stream.iterate(&(&1 + 1))
        |> Elixir.Stream.map(&plain_batch([&1, &1 * 2]))
        |> Elixir.Stream.take(50)

      plain_schema() |> Stream.encode_stream(batches) |> Enum.into(File.stream!(path))

      assert {:ok, %{batches: decoded}} = Stream.decode(File.read!(path))
      assert decoded == Enum.to_list(batches)

      copy = Path.join(tmp, "copy.arrows")
      {:ok, device} = :file.open(copy, [:write, :raw, :binary])
      plain_schema() |> Stream.encode_stream(batches) |> Enum.each(&:file.write(device, &1))
      :ok = :file.close(device)
      assert File.read!(copy) == File.read!(path)
    end

    test "the schema and dictionaries are checked up front, a batch when it is reached" do
      assert_raise ArgumentError, ~r/registry has no entry/, fn ->
        Stream.encode_stream(dict_schema(), [])
      end

      assert_raise ArgumentError, ~r/no referencing field/, fn ->
        Stream.encode_stream(plain_schema(), [], %{0 => utf8(["a"])})
      end

      frames = Stream.encode_stream(plain_schema(), [hd(plain_batches()), dict_batch([0])])
      assert [_schema, _batch] = Enum.take(frames, 2)
      assert_raise ArgumentError, ~r/different schema/, fn -> Enum.to_list(frames) end
    end
  end

  ## ---------------------------------------------------------------------
  ## The stream writer
  ## ---------------------------------------------------------------------

  describe "Stream.writer/2, write_dictionary/4, write_batch/2, finish/1" do
    test "the pieces concatenate to what encode/3 produces" do
      {head, writer} = Stream.writer(plain_schema())
      {frames, writer} = Enum.map_reduce(plain_batches(), writer, &Stream.write_batch(&2, &1))

      assert IO.iodata_to_binary([head, frames, Stream.finish(writer)]) ==
               Stream.encode(plain_schema(), plain_batches())

      assert Stream.finish(writer) == Stream.eos()

      dictionaries = %{0 => utf8(["a", "b"])}
      {head, writer} = Stream.writer(dict_schema(), dictionaries)
      {bytes, writer} = Stream.write_batch(writer, dict_batch([1, 0]))

      assert IO.iodata_to_binary([head, bytes, Stream.finish(writer)]) ==
               Stream.encode(dict_schema(), [dict_batch([1, 0])], dictionaries)
    end

    test "dictionaries may be given up front or written later, before the first batch" do
      {head, writer} = Stream.writer(dict_schema())

      assert_raise ArgumentError, ~r/id 0, but that dictionary has not been written/, fn ->
        Stream.write_batch(writer, dict_batch([0]))
      end

      {dictionary, writer} = Stream.write_dictionary(writer, 0, utf8(["a", "b"]))
      {batch, writer} = Stream.write_batch(writer, dict_batch([1, 0]))
      binary = IO.iodata_to_binary([head, dictionary, batch, Stream.finish(writer)])

      assert binary ==
               Stream.encode(dict_schema(), [dict_batch([1, 0])], %{0 => utf8(["a", "b"])})
    end

    test "replacement and delta dictionaries between batches" do
      {head, writer} = Stream.writer(dict_schema(), %{0 => utf8(["a", "b"])})
      {batch1, writer} = Stream.write_batch(writer, dict_batch([0, 1]))
      {delta, writer} = Stream.write_dictionary(writer, 0, utf8(["c"]), delta: true)
      {batch2, writer} = Stream.write_batch(writer, dict_batch([2, 0]))
      {replacement, writer} = Stream.write_dictionary(writer, 0, utf8(["X"]))
      {batch3, writer} = Stream.write_batch(writer, dict_batch([0, nil]))
      {delta2, writer} = Stream.write_dictionary(writer, 0, utf8(["Y"]), delta: true)
      {batch4, writer} = Stream.write_batch(writer, dict_batch([1]))

      binary =
        IO.iodata_to_binary([
          [head, batch1, delta, batch2, replacement, batch3, delta2, batch4],
          Stream.finish(writer)
        ])

      assert dictionary_messages(binary) == [{0, false}, {0, true}, {0, false}, {0, true}]
      expected = [[["a", "b"]], [["c", "a"]], [["X", nil]], [["Y"]]]
      assert incremental_rows(binary) == expected
      assert decoded_rows(binary, validate: :full) == expected

      assert {:ok, %{dictionaries: %{0 => dictionary}}} = Stream.decode(binary)
      assert Array.to_list(dictionary) == ["a", "b", "c", "X", "Y"]
    end

    test "what does not belong in the stream is refused" do
      {_head, writer} = Stream.writer(dict_schema())

      assert_raise ArgumentError, ~r/delta for dictionary 0.*not been written/, fn ->
        Stream.write_dictionary(writer, 0, utf8(["a"]), delta: true)
      end

      assert_raise ArgumentError, ~r/no referencing field/, fn ->
        Stream.write_dictionary(writer, 7, utf8(["a"]))
      end

      assert_raise ArgumentError, ~r/cannot encode/, fn ->
        Stream.write_dictionary(writer, 0, Array.from_list(Type.int32(), [1]))
      end

      assert_raise ArgumentError, ~r/no referencing field/, fn ->
        Stream.writer(plain_schema(), %{0 => utf8(["a"])})
      end

      {_bytes, writer} = Stream.write_dictionary(writer, 0, utf8(["a"]))

      assert_raise ArgumentError, ~r/different schema/, fn ->
        Stream.write_batch(writer, hd(plain_batches()))
      end

      broken = %{dict_batch([0]) | length: 2}
      assert_raise ArgumentError, ~r/cannot encode/, fn -> Stream.write_batch(writer, broken) end
    end

    test "finish/1 tells a decoder, a stream writer and a file writer apart" do
      {_head, writer} = Stream.writer(dict_schema())
      assert Stream.finish(writer) == Stream.eos()

      {_bytes, writer} = Stream.write_dictionary(writer, 0, utf8(["a"]))
      assert Stream.finish(writer) == Stream.eos()

      assert {:error, %Arrow.DecodeError{}} = Stream.finish(Stream.decoder())
      {:ok, _events, decoder} = Stream.feed(Stream.decoder(), Stream.encode(plain_schema(), []))
      assert Stream.finish(decoder) == :ok

      # A file must be ended by its own module: the end-of-stream marker
      # alone would leave it without a footer.
      {_head, file_writer} = IpcFile.writer(dict_schema())
      assert_raise FunctionClauseError, fn -> Stream.finish(file_writer) end
      assert_raise FunctionClauseError, fn -> IpcFile.finish(writer) end
    end

    test "the two writers are interchangeable" do
      for module <- [Stream, IpcFile] do
        {head, writer} = module.writer(dict_schema())
        {dictionary, writer} = module.write_dictionary(writer, 0, utf8(["a"]))
        {batch, writer} = module.write_batch(writer, dict_batch([0]))
        {delta, writer} = module.write_dictionary(writer, 0, utf8(["b"]), delta: true)
        {batch2, writer} = module.write_batch(writer, dict_batch([1]))

        binary =
          IO.iodata_to_binary([head, dictionary, batch, delta, batch2, module.finish(writer)])

        decode = if module == Stream, do: &Stream.decode/1, else: &IpcFile.decode/1
        assert {:ok, %{dictionaries: dictionaries, batches: [_, second]}} = decode.(binary)
        assert Array.to_list(hd(second.columns), dictionaries) == ["b"]
      end
    end
  end

  ## ---------------------------------------------------------------------
  ## The lazy file reader
  ## ---------------------------------------------------------------------

  describe "File.stream!/1" do
    test "yields the batches of the file, reading one message per batch" do
      batches = for i <- 1..5, do: plain_batch(Enum.to_list(1..(i * 100)))
      binary = IpcFile.encode(plain_schema(), batches)
      test = self()

      read = fn offset, length ->
        send(test, {:read, length})
        {:ok, binary_part(binary, offset, length)}
      end

      assert {:ok, reader} = IpcFile.reader({read, byte_size(binary)})
      footer_reads = reads()
      assert length(footer_reads) == 3

      lazy = IpcFile.stream!(reader)
      assert reads() == []

      assert Enum.take(lazy, 2) == Enum.take(batches, 2)
      assert [first, second] = reads()
      assert first < second and second < byte_size(binary) / 2

      assert Enum.to_list(lazy) == batches
      assert length(reads()) == 5
      assert Enum.to_list(IpcFile.stream!(reader)) == elem(IpcFile.decode(binary), 1).batches
    end

    defp reads do
      receive do
        {:read, length} -> [length | reads()]
      after
        0 -> []
      end
    end

    @tag :tmp_dir
    test "walks a file on disk", %{tmp_dir: tmp} do
      path = Path.join(tmp, "dict.arrow")
      dictionaries = %{0 => utf8(["a", "b"])}
      batches = [dict_batch([0, 1]), dict_batch([nil]), dict_batch([1, 1, 0])]
      File.write!(path, IpcFile.encode(dict_schema(), batches, dictionaries))

      for opts <- [[], [validate: :full]] do
        assert {:ok, reader} = IpcFile.open(path, opts)
        assert {:ok, ^dictionaries} = IpcFile.read_dictionaries(reader)

        assert reader
               |> IpcFile.stream!()
               |> Enum.map(&Array.to_list(hd(&1.columns), dictionaries)) ==
                 [["a", "b"], [nil], ["b", "b", "a"]]

        assert :ok = IpcFile.close(reader)
      end
    end

    test "validate: :full checks indices against the dictionaries, read once" do
      binary =
        IpcFile.encode(dict_schema(), [dict_batch([0]), dict_batch([1])], %{0 => utf8(["a"])})

      assert {:ok, reader} = IpcFile.reader(binary)
      assert [_, _] = Enum.to_list(IpcFile.stream!(reader))

      assert {:ok, reader} = IpcFile.reader(binary, validate: :full)
      lazy = IpcFile.stream!(reader)
      assert [_] = Enum.take(lazy, 1)
      assert_raise Arrow.DecodeError, ~r/index 1/, fn -> Enum.to_list(lazy) end
    end

    test "raises where read_batch/2 returns an error, after the batches before it" do
      batches = plain_batches()
      binary = IpcFile.encode(plain_schema(), batches)
      assert {:ok, reader} = IpcFile.reader(binary)

      # Point the second batch's Block outside the file's data.
      [first, second, third] = reader.batches
      broken = %{reader | batches: [first, %{second | offset: byte_size(binary)}, third]}
      test = self()

      assert {:error, %Arrow.DecodeError{}} = IpcFile.read_batch(broken, 1)

      assert_raise Arrow.DecodeError, ~r/does not lie within the file/, fn ->
        broken |> IpcFile.stream!() |> Enum.each(&send(test, {:batch, &1.length}))
      end

      assert_received {:batch, 3}
      refute_received {:batch, _}

      first_offset = first.offset

      failing = fn
        ^first_offset, _length -> {:error, :eio}
        offset, length -> {:ok, binary_part(binary, offset, length)}
      end

      assert {:ok, reader} = IpcFile.reader({failing, byte_size(binary)})
      assert {:error, {:io, :eio}} = IpcFile.read_batch(reader, 0)

      assert_raise RuntimeError, ~r/cannot read the Arrow IPC file: :eio/, fn ->
        Enum.to_list(IpcFile.stream!(reader))
      end
    end
  end

  ## ---------------------------------------------------------------------
  ## Legacy framing in files
  ## ---------------------------------------------------------------------

  describe "a file in the legacy (pre-0.15) framing" do
    # The file writers of Arrow before 0.15: every message starts with
    # its metadata length, there is no continuation marker, and a Block's
    # metaDataLength counts the 4-byte prefix.
    defp legacy_file(schema, dictionaries, batches) do
      legacy = fn {iodata, meta_len, body_len} ->
        <<0xFFFFFFFF::little-32, rest::binary>> = IO.iodata_to_binary(iodata)
        {rest, meta_len - 4, body_len}
      end

      <<0xFFFFFFFF::little-32, schema_frame::binary>> = frame(Stream.schema_message_frame(schema))

      messages =
        Enum.map(dictionaries, fn {id, values} ->
          {:dictionary, legacy.(Stream.dictionary_batch_message_frame(id, values, schema))}
        end) ++ Enum.map(batches, &{:batch, legacy.(Stream.record_batch_message_frame(&1))})

      {blocks, _offset} =
        Enum.map_reduce(messages, 8 + byte_size(schema_frame), fn {kind, {bytes, meta, body}},
                                                                  offset ->
          {{kind, %{offset: offset, metaDataLength: meta, bodyLength: body}},
           offset + byte_size(bytes)}
        end)

      footer =
        Metadata.encode_footer(
          schema,
          for({:dictionary, block} <- blocks, do: block),
          for({:batch, block} <- blocks, do: block)
        )

      IO.iodata_to_binary([
        "ARROW1\0\0",
        schema_frame,
        Enum.map(messages, fn {_kind, {bytes, _meta, _body}} -> bytes end),
        <<0::32>>,
        footer,
        <<byte_size(footer)::little-32>>,
        "ARROW1"
      ])
    end

    test "is read like any other" do
      batches = plain_batches()
      binary = legacy_file(plain_schema(), %{}, batches)

      assert {:ok, %{schema: schema, batches: ^batches}} = IpcFile.decode(binary, validate: :full)
      assert schema == plain_schema()

      assert {:ok, reader} = IpcFile.reader(binary)
      assert IpcFile.batch_length(reader, 0) == {:ok, 3}
      assert IpcFile.read_batch(reader, 2) == {:ok, List.last(batches)}
      assert Enum.to_list(IpcFile.stream!(reader)) == batches
    end

    test "with dictionaries" do
      dictionaries = %{0 => utf8(["a", "b"])}
      batches = [dict_batch([1, 0, nil])]
      binary = legacy_file(dict_schema(), dictionaries, batches)

      assert IpcFile.decode(binary, validate: :full) ==
               {:ok, %{schema: dict_schema(), dictionaries: dictionaries, batches: batches}}
    end

    test "a Block whose length does not match its message is malformed, not misread" do
      binary = legacy_file(plain_schema(), %{}, plain_batches())
      assert {:ok, reader} = IpcFile.reader(binary)
      [first | rest] = reader.batches

      for block <- [
            %{first | metaDataLength: first.metaDataLength - 8},
            %{first | offset: first.offset + 4},
            %{first | metaDataLength: 8, bodyLength: 0}
          ] do
        assert {:error, %Arrow.DecodeError{kind: :malformed}} =
                 IpcFile.read_batch(%{reader | batches: [block | rest]}, 0)
      end
    end

    test "every bit flip of a legacy file returns, and does not raise" do
      binary = legacy_file(dict_schema(), %{0 => utf8(["a", "b"])}, [dict_batch([1, 0, nil])])

      for byte <- 0..(byte_size(binary) - 1), bit <- 0..7 do
        <<head::binary-size(^byte), value, rest::binary>> = binary
        flipped = <<head::binary, Bitwise.bxor(value, Bitwise.bsl(1, bit)), rest::binary>>

        case IpcFile.decode(flipped, validate: :full) do
          {:ok, %{batches: _}} -> :ok
          {:error, %Arrow.DecodeError{}} -> :ok
        end
      end
    end
  end

  ## ---------------------------------------------------------------------
  ## Hostile input for the new paths
  ## ---------------------------------------------------------------------

  describe "streams with deltas and replacements, damaged" do
    test "every bit flip returns from both decoders, and does not raise" do
      {head, writer} = Stream.writer(dict_schema(), %{0 => utf8(["a", "b"])})
      {batch1, writer} = Stream.write_batch(writer, dict_batch([0, 1]))
      {delta, writer} = Stream.write_dictionary(writer, 0, utf8(["c"]), delta: true)
      {batch2, writer} = Stream.write_batch(writer, dict_batch([2, nil]))
      {replacement, writer} = Stream.write_dictionary(writer, 0, utf8(["X", "Y"]))
      {batch3, writer} = Stream.write_batch(writer, dict_batch([1, 0]))

      binary =
        IO.iodata_to_binary([
          head,
          batch1,
          delta,
          batch2,
          replacement,
          batch3,
          Stream.finish(writer)
        ])

      for byte <- 0..(byte_size(binary) - 1), bit <- 0..7 do
        <<head::binary-size(^byte), value, rest::binary>> = binary
        flipped = <<head::binary, Bitwise.bxor(value, Bitwise.bsl(1, bit)), rest::binary>>

        case Stream.decode(flipped, validate: :full) do
          {:ok, %{batches: batches, dictionaries: dictionaries}} ->
            for batch <- batches do
              assert Arrow.validate(batch, level: :full, dictionaries: dictionaries) == :ok
            end

          {:error, %Arrow.DecodeError{}} ->
            :ok
        end

        case Stream.decode(flipped) do
          {:ok, %{batches: _}} -> :ok
          {:error, %Arrow.DecodeError{}} -> :ok
        end

        try do
          Enum.each(Stream.stream!([flipped]), & &1)
        rescue
          Arrow.DecodeError -> :ok
        end
      end
    end
  end

  ## ---------------------------------------------------------------------
  ## Small chunks
  ## ---------------------------------------------------------------------

  describe "feeding the incremental decoder small chunks" do
    defp big_stream(bytes) do
      schema = Arrow.schema([Arrow.field("blob", Type.binary())])
      blob = Array.from_list(Type.binary(), [:binary.copy(<<0xA5>>, bytes)])
      Stream.encode(schema, [Arrow.record_batch(schema, [blob])])
    end

    # Reductions spent feeding `binary` in chunks of `size` bytes, and
    # the events that came out.
    defp feed_cost(binary, size) do
      chunks = chunked(binary, size)
      :erlang.garbage_collect()
      {:reductions, before} = Process.info(self(), :reductions)

      {events, decoder} =
        Enum.reduce(chunks, {[], Stream.decoder()}, fn chunk, {events, decoder} ->
          {:ok, new, decoder} = Stream.feed(decoder, chunk)
          {[new | events], decoder}
        end)

      {:reductions, after_} = Process.info(self(), :reductions)
      assert :ok = Stream.finish(decoder)
      {after_ - before, events |> Enum.reverse() |> List.flatten()}
    end

    test "a 1 MiB message in 64-byte chunks costs time linear in its size" do
      small = big_stream(256 * 1024)
      large = big_stream(1024 * 1024)

      {small_cost, [{:schema, _}, {:record_batch, _, _}, :end_of_stream]} = feed_cost(small, 64)

      {large_cost, [{:schema, _}, {:record_batch, batch, _}, :end_of_stream]} =
        feed_cost(large, 64)

      assert byte_size(hd(batch.columns).values) == 1024 * 1024

      # Four times the bytes in four times the chunks: four times the
      # work. Flattening what has arrived at every chunk would make it
      # sixteen times.
      assert large_cost < small_cost * 6,
             "#{small_cost} reductions for 256 KiB, #{large_cost} for 1 MiB"

      # And per chunk it is a small constant: a few dozen reductions, not
      # work that grows with what is buffered.
      assert large_cost / (byte_size(large) / 64) < 200
    end

    test "the metadata of a message is parsed once, however many chunks it arrives in" do
      binary = big_stream(64 * 1024)
      chunks = chunked(binary, 64)

      # A process cannot trace itself: the feeding happens in a task.
      task =
        Task.async(fn ->
          receive do
            :go -> :ok
          end

          {events, decoder} =
            Enum.reduce(chunks, {[], Stream.decoder()}, fn chunk, {events, decoder} ->
              {:ok, new, decoder} = Stream.feed(decoder, chunk)
              {events ++ new, decoder}
            end)

          {events, Stream.finish(decoder)}
        end)

      :erlang.trace_pattern({Metadata, :decode_message, 1}, true, [:local])
      :erlang.trace(task.pid, true, [:call])

      try do
        send(task.pid, :go)
        assert {[{:schema, _}, {:record_batch, _, _}, :end_of_stream], :ok} = Task.await(task)
        reference = :erlang.trace_delivered(task.pid)
        assert_receive {:trace_delivered, _pid, ^reference}
      after
        :erlang.trace_pattern({Metadata, :decode_message, 1}, false, [:local])
      end

      calls = for {:trace, _, :call, {Metadata, :decode_message, _}} <- flush(), do: :call
      # The Schema message and the RecordBatch message.
      assert length(calls) == 2
    end

    defp flush do
      receive do
        message -> [message | flush()]
      after
        0 -> []
      end
    end

    test "the message is copied once: its buffers are sub-binaries of one binary" do
      binary = big_stream(64 * 1024)
      {_cost, [_, {:record_batch, batch, _}, _]} = feed_cost(binary, 64)
      values = hd(batch.columns).values

      assert :binary.referenced_byte_size(values) < byte_size(binary) + 64
    end
  end
end
