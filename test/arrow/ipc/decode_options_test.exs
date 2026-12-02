# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.Ipc.DecodeOptionsTest do
  @moduledoc """
  The `:copy` option of the decoders: decoded buffers are sub-binaries of
  the input by default, so one small column keeps the whole input alive;
  with `copy: true` every buffer is a binary of its own.

  (`:validate` is covered by validation_test.exs and incremental_test.exs,
  `:max_rows` by validation_test.exs.)
  """

  use ExUnit.Case, async: true

  alias Arrow.{Array, Type}
  alias Arrow.Ipc.File, as: IpcFile
  alias Arrow.Ipc.Stream

  @rows 2000

  defp payload do
    schema =
      Arrow.schema([
        Arrow.field("i", Type.int64()),
        Arrow.field("s", Type.utf8()),
        Arrow.field("l", Type.list(), children: [Arrow.field("item", Type.int32())]),
        Arrow.field("d", Type.utf8(), dictionary: Arrow.dictionary_encoding(3, Type.int16()))
      ])

    ints = for i <- 1..@rows, do: if(rem(i, 10) == 0, do: nil, else: i)
    strings = for i <- 1..@rows, do: "value-#{i}"
    lists = for i <- 1..@rows, do: [i, i + 1]

    {indices, dictionary} =
      Array.dictionary_from_list(Type.utf8(), Enum.map(1..@rows, &"entry-#{rem(&1, 500)}"),
        index_type: Type.int16()
      )

    columns = [
      Array.from_list(Type.int64(), ints),
      Array.from_list(Type.utf8(), strings),
      Array.from_list(Enum.at(schema.fields, 2), lists),
      Array.dictionary(3, indices)
    ]

    {schema, [Arrow.record_batch(schema, columns)], %{3 => dictionary}}
  end

  defp buffers(%{dictionary_id: _, indices: indices}), do: buffers(indices)

  defp buffers(array) do
    own = for key <- [:validity, :offsets, :values], is_binary(array[key]), do: array[key]
    nested = for %{} = child <- [array[:values] | array[:children] || []], do: buffers(child)
    own ++ List.flatten(nested)
  end

  defp all_buffers(batches, dictionaries) do
    Enum.flat_map(batches, fn batch -> Enum.flat_map(batch.columns, &buffers/1) end) ++
      Enum.flat_map(Map.values(dictionaries), &buffers/1)
  end

  # Every buffer references about as many bytes as it has (the runtime may
  # round a binary's allocation up), not the input it came out of.
  defp assert_detached(buffers, input) do
    assert buffers != []

    for buffer <- buffers do
      assert :binary.referenced_byte_size(buffer) < byte_size(buffer) + 64
      assert :binary.referenced_byte_size(buffer) < div(byte_size(input), 2)
    end
  end

  defp assert_pinning(buffers, input) do
    assert Enum.any?(buffers, &(:binary.referenced_byte_size(&1) == byte_size(input)))
  end

  setup_all do
    {schema, batches, dictionaries} = payload()

    %{
      schema: schema,
      batches: batches,
      dictionaries: dictionaries,
      stream: Stream.encode(schema, batches, dictionaries),
      ipc_file: IpcFile.encode(schema, batches, dictionaries)
    }
  end

  test "Stream.decode/2", ctx do
    {:ok, plain} = Stream.decode(ctx.stream)
    assert_pinning(all_buffers(plain.batches, plain.dictionaries), ctx.stream)

    {:ok, copied} = Stream.decode(ctx.stream, copy: true)
    assert_detached(all_buffers(copied.batches, copied.dictionaries), ctx.stream)
    assert copied == plain
    assert copied.batches == ctx.batches
  end

  test "the incremental decoder", ctx do
    {:ok, events, decoder} = Stream.feed(Stream.decoder(copy: true), ctx.stream)
    assert :ok = Stream.finish(decoder)

    assert [{:schema, _}, {:dictionary, 3, dictionary}, {:record_batch, batch, registry}, _eos] =
             events

    assert registry == %{3 => dictionary}
    assert_detached(all_buffers([batch], registry), ctx.stream)
    assert [batch] == ctx.batches
  end

  test "File.decode/2 and a reader over a binary", ctx do
    {:ok, plain} = IpcFile.decode(ctx.ipc_file)
    assert_pinning(all_buffers(plain.batches, plain.dictionaries), ctx.ipc_file)

    {:ok, copied} = IpcFile.decode(ctx.ipc_file, copy: true)
    assert_detached(all_buffers(copied.batches, copied.dictionaries), ctx.ipc_file)
    assert copied == plain

    {:ok, reader} = IpcFile.reader(ctx.ipc_file, copy: true, validate: :full)
    {:ok, batch} = IpcFile.read_batch(reader, 0)
    {:ok, dictionaries} = IpcFile.read_dictionaries(reader)
    assert_detached(all_buffers([batch], dictionaries), ctx.ipc_file)
    assert [batch] == ctx.batches
  end

  test "a sliced batch is compacted by the copy", ctx do
    [batch] = ctx.batches
    slice = %{batch | length: 10, columns: Enum.map(batch.columns, &Array.slice(&1, 1000, 10))}
    stream = Stream.encode(ctx.schema, [slice], ctx.dictionaries)

    {:ok, %{batches: [plain]}} = Stream.decode(stream)
    {:ok, %{batches: [copied]}} = Stream.decode(stream, copy: true)

    assert Enum.map(copied.columns, &Array.to_list(&1, ctx.dictionaries)) ==
             Enum.map(plain.columns, &Array.to_list(&1, ctx.dictionaries))

    # The encoder wrote the whole values buffer of the sliced utf8 column;
    # the copy keeps the ten strings.
    assert byte_size(Enum.at(plain.columns, 1).values) > 10_000
    assert byte_size(Enum.at(copied.columns, 1).values) == 100
  end

  test "option values are checked" do
    assert_raise ArgumentError, ~r/:copy must be a boolean/, fn ->
      Stream.decode(<<>>, copy: 1)
    end

    assert_raise ArgumentError, ~r/:validate/, fn -> IpcFile.decode(<<>>, validate: :none) end
    assert_raise ArgumentError, fn -> Stream.decoder(copies: true) end
  end
end
