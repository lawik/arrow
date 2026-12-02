# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.Ipc.SlicedArraysTest do
  @moduledoc """
  `Arrow.Array.slice/3` produces arrays the Arrow format allows but the
  builders never do: offsets that do not start at zero, and values buffers
  or child arrays longer than the offsets refer to. Validation (both
  levels) must accept them, both encoders must write them, and every
  decoder must read back the same values.
  """

  use ExUnit.Case, async: true

  alias Arrow.{Array, Type}
  alias Arrow.Ipc.File, as: IpcFile
  alias Arrow.Ipc.Stream

  @rows 21

  defp field(name, type, opts \\ []), do: Arrow.field(name, type, opts)

  # {field, values}; every column has @rows rows and some nulls.
  defp columns do
    ints = for i <- 0..(@rows - 1), do: if(rem(i, 5) == 2, do: nil, else: i * 7 - 30)

    strings =
      for i <- 0..(@rows - 1),
          do: if(rem(i, 4) == 1, do: nil, else: String.duplicate("s", rem(i, 6)) <> "#{i}")

    lists =
      for i <- 0..(@rows - 1),
          do: if(rem(i, 6) == 3, do: nil, else: Enum.to_list(i..(i + rem(i, 4))) |> tl())

    [
      {field("i32", Type.int32()), ints},
      {field("i32_no_nulls", Type.int32(), nullable: false), Enum.to_list(1..@rows)},
      {field("bool", Type.bool()),
       for(i <- 0..(@rows - 1), do: if(rem(i, 7) == 0, do: nil, else: rem(i, 3) == 0))},
      {field("f64", Type.float64()), Enum.map(ints, &(&1 && &1 / 4))},
      {field("utf8", Type.utf8()), strings},
      {field("large_utf8", Type.large_utf8()), strings},
      {field("binary", Type.binary()), strings},
      {field("fsb", Type.fixed_size_binary(3)),
       for(i <- 0..(@rows - 1), do: if(rem(i, 9) == 4, do: nil, else: <<i, i + 1, i + 2>>))},
      {field("list", Type.list(), children: [field("item", Type.int32())]), lists},
      {field("large_list", Type.large_list(), children: [field("item", Type.utf8())]),
       Enum.map(lists, &(&1 && Enum.map(&1, fn v -> "v#{v}" end)))},
      {field("list_of_lists", Type.list(),
         children: [field("item", Type.list(), children: [field("item", Type.int32())])]
       ), Enum.map(lists, &(&1 && [&1, [], &1]))},
      {field("fsl", Type.fixed_size_list(2), children: [field("item", Type.int32())]),
       for(i <- 0..(@rows - 1), do: if(rem(i, 8) == 5, do: nil, else: [i, nil]))},
      {field("struct", Type.struct(),
         children: [field("a", Type.int32()), field("b", Type.utf8())]
       ),
       for(i <- 0..(@rows - 1), do: if(rem(i, 10) == 6, do: nil, else: [i, Enum.at(strings, i)]))},
      {field("map", Type.map(),
         children: [
           field("entries", Type.struct(),
             nullable: false,
             children: [field("key", Type.utf8(), nullable: false), field("value", Type.int32())]
           )
         ]
       ),
       for(
         i <- 0..(@rows - 1),
         do: if(rem(i, 7) == 2, do: nil, else: for(k <- 0..rem(i, 3)//1, k > 0, do: {"k#{k}", i}))
       )},
      {field("null", Type.null()), List.duplicate(nil, @rows)}
    ]
  end

  defp sliced_batch(offset, length) do
    {fields, values} = Enum.unzip(columns())
    dict_field = field("dict", Type.utf8(), dictionary: Arrow.dictionary_encoding(0, Type.int8()))
    dict_values = for i <- 0..(@rows - 1), do: if(rem(i, 5) == 0, do: nil, else: "d#{rem(i, 4)}")

    {indices, dictionary} =
      Array.dictionary_from_list(Type.utf8(), dict_values, index_type: Type.int8())

    dict_column = Array.dictionary(0, indices)

    schema = Arrow.schema(fields ++ [dict_field])

    columns =
      fields
      |> Enum.zip(values)
      |> Enum.map(fn {field, values} -> Array.from_list(field, values) end)
      |> Kernel.++([dict_column])
      |> Enum.map(&Array.slice(&1, offset, length))

    expected = Enum.map(values ++ [dict_values], &Enum.slice(&1, offset, length))
    {schema, Arrow.record_batch(schema, columns, length: length), %{0 => dictionary}, expected}
  end

  defp lists(batch, dictionaries), do: Enum.map(batch.columns, &Array.to_list(&1, dictionaries))

  defp feed_bytewise(binary) do
    {events, decoder} =
      for <<byte <- binary>>, reduce: {[], Stream.decoder(validate: :full)} do
        {events, decoder} ->
          {:ok, new, decoder} = Stream.feed(decoder, <<byte>>)
          {events ++ new, decoder}
      end

    assert :ok = Stream.finish(decoder)
    events
  end

  # Not multiples of 8 (bitmaps are re-packed), multiples of 8 (bitmaps are
  # sub-binaries), a single slot, the tail, and nothing at all.
  for {offset, length} <- [{3, 9}, {8, 8}, {16, 5}, {5, 1}, {1, 20}, {13, 0}, {0, 21}] do
    describe "slice(#{offset}, #{length})" do
      setup do
        {schema, batch, dictionaries, expected} = sliced_batch(unquote(offset), unquote(length))
        %{schema: schema, batch: batch, dictionaries: dictionaries, expected: expected}
      end

      test "is what it says, and valid at both levels", ctx do
        assert lists(ctx.batch, ctx.dictionaries) == ctx.expected
        assert :ok = Arrow.validate(ctx.batch)
        assert :ok = Arrow.validate(ctx.batch, level: :full, dictionaries: ctx.dictionaries)
      end

      test "round-trips through the stream format", ctx do
        iodata = Stream.encode_to_iodata(ctx.schema, [ctx.batch], ctx.dictionaries)
        binary = Stream.encode(ctx.schema, [ctx.batch], ctx.dictionaries)
        assert IO.iodata_to_binary(iodata) == binary

        for level <- [:basic, :full] do
          assert {:ok, %{schema: schema, dictionaries: dictionaries, batches: [batch]}} =
                   Stream.decode(binary, validate: level)

          assert schema == ctx.schema
          assert lists(batch, dictionaries) == ctx.expected
        end
      end

      test "round-trips through the incremental stream decoder", ctx do
        binary = Stream.encode(ctx.schema, [ctx.batch], ctx.dictionaries)

        assert [
                 {:schema, _},
                 {:dictionary, 0, _},
                 {:record_batch, batch, dictionaries},
                 :end_of_stream
               ] =
                 feed_bytewise(binary)

        assert lists(batch, dictionaries) == ctx.expected
      end

      test "round-trips through the file format", ctx do
        binary = IpcFile.encode(ctx.schema, [ctx.batch], ctx.dictionaries)

        {head, writer} = IpcFile.writer(ctx.schema, ctx.dictionaries)
        {bytes, writer} = IpcFile.write_batch(writer, ctx.batch)
        assert IO.iodata_to_binary([head, bytes, IpcFile.finish(writer)]) == binary

        for level <- [:basic, :full] do
          assert {:ok, %{dictionaries: dictionaries, batches: [batch]}} =
                   IpcFile.decode(binary, validate: level)

          assert lists(batch, dictionaries) == ctx.expected

          assert {:ok, reader} = IpcFile.reader(binary, validate: level)
          assert {:ok, ^batch} = IpcFile.read_batch(reader, 0)
        end
      end

      test "round-trips through the integration JSON format", ctx do
        json = IO.iodata_to_binary(Arrow.Json.encode(ctx.schema, [ctx.batch], ctx.dictionaries))

        assert {:ok, %{schema: schema, dictionaries: dictionaries, batches: [batch]}} =
                 Arrow.Json.decode(json)

        assert schema == ctx.schema
        assert lists(batch, dictionaries) == ctx.expected
        assert :ok = Arrow.validate(batch, level: :full, dictionaries: dictionaries)
      end

      test "a copy is compact, equal, and encodes to no more bytes", ctx do
        copy = %{ctx.batch | columns: Enum.map(ctx.batch.columns, &Array.copy/1)}
        assert :ok = Arrow.validate(copy, level: :full, dictionaries: ctx.dictionaries)
        assert lists(copy, ctx.dictionaries) == ctx.expected

        assert byte_size(Stream.encode(ctx.schema, [copy], ctx.dictionaries)) <=
                 byte_size(Stream.encode(ctx.schema, [ctx.batch], ctx.dictionaries))
      end
    end
  end

  test "a slice of a slice, and of a decoded batch" do
    {schema, batch, dictionaries, expected} = sliced_batch(2, 17)
    again = %{batch | length: 6, columns: Enum.map(batch.columns, &Array.slice(&1, 5, 6))}
    assert :ok = Arrow.validate(again, level: :full, dictionaries: dictionaries)

    {:ok, %{batches: [decoded]}} = Stream.decode(Stream.encode(schema, [again], dictionaries))
    assert lists(decoded, dictionaries) == Enum.map(expected, &Enum.slice(&1, 5, 6))

    thrice = %{decoded | length: 2, columns: Enum.map(decoded.columns, &Array.slice(&1, 3, 2))}
    {:ok, %{batches: [decoded]}} = IpcFile.decode(IpcFile.encode(schema, [thrice], dictionaries))
    assert lists(decoded, dictionaries) == Enum.map(expected, &Enum.slice(&1, 8, 2))
  end
end
