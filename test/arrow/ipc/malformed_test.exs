# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.Ipc.MalformedTest do
  @moduledoc """
  Decoders must reject malformed input with `{:error,
  %Arrow.DecodeError{kind: :malformed}}` — never raise, hang, or return
  data. The typed struct is the stable error contract; its `:kind`
  distinguishes corrupt input from deliberately unsupported features.

  Also covers the `decode!/1` variants: payload on success, raised
  `Arrow.DecodeError` on failure.
  """

  use ExUnit.Case, async: true

  alias Arrow.{Array, Buffer, Type}
  alias Arrow.Ipc.File, as: IpcFile
  alias Arrow.Ipc.Stream

  defp valid_payload do
    schema = Arrow.schema([Arrow.field("x", Type.int32(), nullable: false)])

    batch =
      Arrow.record_batch(
        schema,
        [
          Array.new(Type.int32(),
            length: 2,
            null_count: 0,
            values: Buffer.pack_primitive([1, 2], :int32)
          )
        ],
        length: 2
      )

    {schema, [batch]}
  end

  describe "Stream.decode/1" do
    test "empty binary" do
      assert {:error, %Arrow.DecodeError{kind: :malformed}} = Stream.decode(<<>>)
    end

    test "garbage bytes" do
      assert {:error, %Arrow.DecodeError{kind: :malformed}} = Stream.decode(<<1, 2, 3>>)
    end

    test "end-of-stream marker with no Schema message" do
      assert {:error, %Arrow.DecodeError{kind: :malformed}} =
               Stream.decode(<<0xFFFFFFFF::little-32, 0::little-32>>)
    end

    test "valid stream truncated mid-body" do
      {schema, batches} = valid_payload()
      bin = Stream.encode(schema, batches)

      assert {:error, %Arrow.DecodeError{kind: :malformed}} =
               Stream.decode(binary_part(bin, 0, byte_size(bin) - 9))
    end
  end

  describe "File.decode/1" do
    test "wrong magic" do
      assert {:error, %Arrow.DecodeError{kind: :malformed}} =
               IpcFile.decode("NOTANARROWFILE000000")
    end

    test "buffer smaller than the fixed framing" do
      assert {:error, %Arrow.DecodeError{kind: :malformed}} = IpcFile.decode("ARROW1")
    end

    test "valid file with truncated tail" do
      {schema, batches} = valid_payload()
      bin = IpcFile.encode(schema, batches)

      assert {:error, %Arrow.DecodeError{kind: :malformed}} =
               IpcFile.decode(binary_part(bin, 0, byte_size(bin) - 7))
    end

    test "footer length pointing outside the buffer" do
      {schema, batches} = valid_payload()
      bin = IpcFile.encode(schema, batches)
      prefix = binary_part(bin, 0, byte_size(bin) - 10)

      assert {:error, %Arrow.DecodeError{kind: :malformed}} =
               IpcFile.decode(prefix <> <<999_999_999::little-signed-32, "ARROW1">>)
    end
  end

  ## ---------------------------------------------------------------------
  ## Systematic corruption: whatever the bytes, the decoders return
  ## {:ok, _} or {:error, %Arrow.DecodeError{}} — they never raise and
  ## never hang.
  ## ---------------------------------------------------------------------

  # A small payload that exercises every layout: validity, offsets,
  # bitmaps, nesting, a null column and a dictionary.
  defp rich_payload do
    int32 = fn values ->
      Array.new(Type.int32(),
        length: length(values),
        values: Buffer.pack_primitive(values, :int32)
      )
    end

    utf8 = fn strings ->
      Array.new(Type.utf8(),
        length: length(strings),
        offsets: Buffer.pack_int32_offsets(Enum.map(strings, &byte_size/1)),
        values: IO.iodata_to_binary(strings)
      )
    end

    {validity, 1} = Buffer.pack_validity([1, 0, 1])

    schema =
      Arrow.schema([
        Arrow.field("i", Type.int32()),
        Arrow.field("s", Type.utf8()),
        Arrow.field("b", Type.bool()),
        Arrow.field("l", Type.list(), children: [Arrow.field("item", Type.int32())]),
        Arrow.field("st", Type.struct(),
          children: [Arrow.field("a", Type.int32()), Arrow.field("n", Type.null())]
        ),
        Arrow.field("d", Type.utf8(), dictionary: Arrow.dictionary_encoding(0, Type.int8())),
        Arrow.field("f", Type.fixed_size_list(2), children: [Arrow.field("item", Type.int32())])
      ])

    batch =
      Arrow.record_batch(schema, [
        %{int32.([1, 2, 3]) | null_count: 1, validity: validity},
        utf8.(["a", "bb", "ccc"]),
        Array.new(Type.bool(), length: 3, values: Buffer.pack_bool_values([1, 0, 1])),
        Array.new(Type.list(),
          length: 3,
          offsets: Buffer.pack_int32_offsets([1, 0, 2]),
          values: int32.([7, 8, 9])
        ),
        Array.new(Type.struct(), length: 3, children: [int32.([4, 5, 6]), Array.null(3)]),
        Array.dictionary(0, Array.new(Type.int8(), length: 3, values: <<0, 1, 0>>)),
        Array.new(Type.fixed_size_list(2), length: 3, values: int32.([1, 2, 3, 4, 5, 6]))
      ])

    {schema, [batch, batch], %{0 => utf8.(["x", "y"])}}
  end

  # Decodes `binary` whole at the :full validation level, which must
  # return a result and must not raise; what it accepts must be walkable.
  defp survive(format, binary) do
    result = decode(format, binary, validate: :full)
    assert_result(result)

    with {:ok, %{batches: batches, dictionaries: dictionaries}} <- result do
      for batch <- batches, column <- batch.columns do
        Arrow.Logical.to_list(column, dictionaries)
      end
    end

    result
  end

  # The other ways of reading `binary`: the default validation level and
  # the incremental stream decoder / random-access file reader.
  defp survive_piecewise(:stream, binary) do
    assert_result(Stream.decode(binary))
    chunks = for <<chunk::binary-size(61) <- binary>>, do: chunk
    tail = binary_part(binary, length(chunks) * 61, rem(byte_size(binary), 61))
    feed_all(chunks ++ [tail], Stream.decoder())
  end

  defp survive_piecewise(:file, binary) do
    assert_result(IpcFile.decode(binary))

    with {:ok, reader} <- assert_result(IpcFile.reader(binary)) do
      assert_result(IpcFile.read_dictionaries(reader))

      for index <- 0..(min(IpcFile.batch_count(reader), 4) - 1)//1 do
        assert_result(IpcFile.batch_length(reader, index))
        assert_result(IpcFile.read_batch(reader, index))
      end
    end
  end

  defp feed_all([], decoder), do: assert_result(Stream.finish(decoder))

  defp feed_all([chunk | chunks], decoder) do
    case Stream.feed(decoder, chunk) do
      {:ok, events, decoder} when is_list(events) -> feed_all(chunks, decoder)
      other -> assert_result(other)
    end
  end

  defp assert_result(result) do
    assert match?(:ok, result) or match?({:ok, _}, result) or
             match?(
               {:error, %Arrow.DecodeError{kind: kind}} when kind in [:malformed, :unsupported],
               result
             )

    result
  end

  defp decode(:stream, binary, opts), do: Stream.decode(binary, opts)
  defp decode(:file, binary, opts), do: IpcFile.decode(binary, opts)

  defp encoded(:stream) do
    {schema, batches, dictionaries} = rich_payload()
    Stream.encode(schema, batches, dictionaries)
  end

  defp encoded(:file) do
    {schema, batches, dictionaries} = rich_payload()
    IpcFile.encode(schema, batches, dictionaries)
  end

  defp truncations(format) do
    binary = encoded(format)

    for size <- 0..(byte_size(binary) - 1) do
      truncated = binary_part(binary, 0, size)
      survive_piecewise(format, truncated)
      {size, byte_size(binary), survive(format, truncated)}
    end
  end

  defp bit_flips(format) do
    binary = encoded(format)

    for bit <- 0..(bit_size(binary) - 1) do
      <<head::bitstring-size(^bit), value::1, tail::bitstring>> = binary
      flipped = <<head::bitstring, 1 - value::1, tail::bitstring>>
      survive(format, flipped)
      if rem(bit, 5) == 0, do: survive_piecewise(format, flipped)
    end
  end

  defp garbage_bursts(format, count) do
    binary = encoded(format)
    :rand.seed(:exsss, {2026, 12, 2})

    for _ <- 1..count do
      offset = :rand.uniform(byte_size(binary)) - 1
      length = min(:rand.uniform(12), byte_size(binary) - offset)
      garbage = :rand.bytes(length)

      <<head::binary-size(^offset), _::binary-size(^length), tail::binary>> = binary
      corrupted = <<head::binary, garbage::binary, tail::binary>>
      survive(format, corrupted)
      survive_piecewise(format, corrupted)
    end
  end

  defp extreme_bytes(format) do
    binary = encoded(format)

    for offset <- 0..(byte_size(binary) - 1), value <- [0x00, 0x7F, 0x80, 0xFF] do
      <<head::binary-size(^offset), _, tail::binary>> = binary
      survive(format, <<head::binary, value, tail::binary>>)
    end
  end

  describe "corrupted stream" do
    @describetag timeout: 120_000

    test "the intact input decodes every way" do
      assert {:ok, %{batches: [_, _], dictionaries: %{0 => _}}} =
               survive(:stream, encoded(:stream))

      assert :ok = survive_piecewise(:stream, encoded(:stream))
    end

    test "truncated at every byte offset" do
      # A stream cut at a message boundary is a shorter valid stream: it
      # loses whole batches, never part of one. Cut anywhere else it is
      # malformed.
      for {size, full_size, result} <- truncations(:stream) do
        case result do
          {:ok, %{batches: batches}} -> assert length(batches) < 2 or size == full_size - 8
          {:error, error} -> assert error.kind == :malformed
        end
      end
    end

    test "with every single bit flipped", do: bit_flips(:stream)
    test "with random bursts of garbage", do: garbage_bursts(:stream, 1000)
    test "with every byte forced to an extreme value", do: extreme_bytes(:stream)
  end

  describe "corrupted file" do
    @describetag timeout: 120_000

    test "the intact input decodes every way" do
      assert {:ok, %{batches: [_, _], dictionaries: %{0 => _}}} = survive(:file, encoded(:file))
      survive_piecewise(:file, encoded(:file))
    end

    test "truncated at every byte offset" do
      # A file is never valid without its tail.
      for {_size, _full_size, result} <- truncations(:file) do
        assert {:error, %Arrow.DecodeError{kind: :malformed}} = result
      end
    end

    test "with every single bit flipped", do: bit_flips(:file)
    test "with random bursts of garbage", do: garbage_bursts(:file, 1000)
    test "with every byte forced to an extreme value", do: extreme_bytes(:file)
  end

  describe "Json.decode/1" do
    test "invalid JSON" do
      assert {:error, %Arrow.DecodeError{kind: :malformed}} = Arrow.Json.decode("{")
    end

    test "JSON object missing the schema key" do
      assert {:error, %Arrow.DecodeError{kind: :malformed}} = Arrow.Json.decode("{}")
    end
  end

  describe "decode!/1" do
    test "Stream.decode! returns the payload on success" do
      {schema, batches} = valid_payload()
      bin = Stream.encode(schema, batches)

      assert %{schema: ^schema, dictionaries: %{}, batches: [_]} = Stream.decode!(bin)
    end

    test "Stream.decode! raises Arrow.DecodeError on malformed input" do
      assert_raise Arrow.DecodeError, fn -> Stream.decode!(<<1, 2, 3>>) end
    end

    test "File.decode! returns the payload on success" do
      {schema, batches} = valid_payload()
      bin = IpcFile.encode(schema, batches)

      assert %{schema: ^schema, dictionaries: %{}, batches: [_]} = IpcFile.decode!(bin)
    end

    test "File.decode! raises Arrow.DecodeError on malformed input" do
      assert_raise Arrow.DecodeError, fn -> IpcFile.decode!("NOTANARROWFILE000000") end
    end

    test "Json.decode! returns the payload on success" do
      {schema, batches} = valid_payload()
      json = schema |> Arrow.Json.encode(batches) |> IO.iodata_to_binary()

      assert %{schema: ^schema, dictionaries: %{}, batches: [_]} = Arrow.Json.decode!(json)
    end

    test "Json.decode! raises Arrow.DecodeError on malformed input" do
      assert_raise Arrow.DecodeError, fn -> Arrow.Json.decode!("{") end
    end
  end
end
