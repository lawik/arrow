# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.Ipc.SharedSubtreeTest do
  @moduledoc """
  Regression test for metadata that describes exponentially more tables
  than it has bytes.

  FlatBuffers offsets cannot form a cycle, but nothing stops two offsets
  from pointing at the same table. A schema in which every Field's
  `children` vector points twice at the same child, nested N levels deep,
  is a few kilobytes that describe 2^N fields. Version 0.1.0 walked all of
  them: a message of about 3 KB took 6.6 s and 636 MB to decode.

  The metadata decoder now charges every table it visits against a budget
  derived from the size of the buffer, so such input is refused after work
  proportional to its size.
  """

  use ExUnit.Case, async: true

  alias Arrow.Ipc.File, as: IpcFile
  alias Arrow.Ipc.Stream
  alias Arrow.Type

  @depth 30
  # Reductions, not time: a loaded machine cannot fail the test, and
  # walking the tables the metadata describes — two million of them at
  # depth 20, two billion at depth 30 — cannot pass it. Refusing takes a
  # few thousand reductions, plus a few dozen per chunk fed.
  @max_reductions 500_000

  ## ---------------------------------------------------------------------
  ## A minimal FlatBuffers reader, enough to find and patch `children`
  ## ---------------------------------------------------------------------

  defp u16(buf, pos), do: :binary.decode_unsigned(binary_part(buf, pos, 2), :little)
  defp u32(buf, pos), do: :binary.decode_unsigned(binary_part(buf, pos, 4), :little)

  defp i32(buf, pos) do
    <<value::little-signed-32>> = binary_part(buf, pos, 4)
    value
  end

  # Follows the offset stored at `pos`.
  defp follow(buf, pos), do: pos + u32(buf, pos)

  # The absolute position of the table field in vtable slot `slot`, or nil
  # when the table does not have it.
  defp field(buf, table, slot) do
    vtable = table - i32(buf, table)

    case 4 + 2 * slot < u16(buf, vtable) and u16(buf, vtable + 4 + 2 * slot) do
      false -> nil
      0 -> nil
      offset -> table + offset
    end
  end

  defp table(buf, table, slot), do: follow(buf, field(buf, table, slot))

  # Field.children is slot 5. Wherever a Field has two children, makes
  # the second entry of the vector point at the first child, then does
  # the same inside that child.
  defp share_children(buf, field) do
    with pos when pos != nil <- field(buf, field, 5),
         vector = follow(buf, pos),
         2 <- u32(buf, vector) do
      first = vector + 4
      second = vector + 8
      child = follow(buf, first)

      buf =
        binary_part(buf, 0, second) <>
          <<child - second::little-32>> <>
          binary_part(buf, second + 4, byte_size(buf) - second - 4)

      share_children(buf, child)
    else
      _ -> buf
    end
  end

  # Schema.fields is slot 1; the bomb is planted in the first field.
  defp bomb_schema(buf, schema), do: share_children(buf, follow(buf, table(buf, schema, 1) + 4))

  ## ---------------------------------------------------------------------
  ## Inputs
  ## ---------------------------------------------------------------------

  defp nested(0), do: Arrow.field("leaf", Type.int8())

  defp nested(depth),
    do:
      Arrow.field("s", Type.struct(),
        children: [nested(depth - 1), Arrow.field("x", Type.int8())]
      )

  defp schema(depth), do: Arrow.schema([nested(depth)])

  defp stream(depth, bomb?) do
    {frame, _size} = Stream.schema_message_frame(schema(depth))
    <<prefix::binary-size(8), metadata::binary>> = IO.iodata_to_binary(frame)

    # Message.header is slot 2, and holds the Schema table.
    metadata =
      if bomb?,
        do: bomb_schema(metadata, table(metadata, follow(metadata, 0), 2)),
        else: metadata

    prefix <> metadata <> Stream.eos()
  end

  defp file(depth, bomb?) do
    file = IpcFile.encode(schema(depth), [])
    footer_end = byte_size(file) - 10
    <<footer_length::little-signed-32>> = binary_part(file, footer_end, 4)
    footer_start = footer_end - footer_length
    footer = binary_part(file, footer_start, footer_length)

    # Footer.schema is slot 1.
    footer =
      if bomb?, do: bomb_schema(footer, table(footer, follow(footer, 0), 1)), else: footer

    binary_part(file, 0, footer_start) <> footer <> binary_part(file, footer_end, 10)
  end

  defp bounded(fun) do
    {:reductions, before} = Process.info(self(), :reductions)
    result = fun.()
    {:reductions, after_} = Process.info(self(), :reductions)
    assert after_ - before < @max_reductions, "took #{after_ - before} reductions"
    result
  end

  defp assert_refused(result) do
    assert {:error, %Arrow.DecodeError{kind: :malformed, message: message}} = result
    assert message =~ "more tables than its size allows"
  end

  ## ---------------------------------------------------------------------
  ## Tests
  ## ---------------------------------------------------------------------

  test "the inputs are small, and valid until the children are shared" do
    assert byte_size(stream(@depth, true)) < 8_192
    assert byte_size(file(@depth, true)) < 16_384

    assert {:ok, %{schema: schema}} = Stream.decode(stream(@depth, false))
    assert schema == schema(@depth)
    assert {:ok, %{schema: ^schema}} = IpcFile.decode(file(@depth, false))
  end

  for depth <- [20, @depth] do
    test "Stream.decode/2 refuses a depth-#{depth} shared-children schema" do
      bin = stream(unquote(depth), true)
      assert_refused(bounded(fn -> Stream.decode(bin) end))
    end
  end

  test "the incremental stream decoder refuses it, whatever the chunking" do
    bin = stream(@depth, true)

    assert_refused(bounded(fn -> Stream.feed(Stream.decoder(), bin) end))

    result =
      bounded(fn ->
        Enum.reduce_while(:binary.bin_to_list(bin), Stream.decoder(), fn byte, decoder ->
          case Stream.feed(decoder, <<byte>>) do
            {:ok, [], decoder} -> {:cont, decoder}
            {:error, _} = error -> {:halt, error}
          end
        end)
      end)

    assert_refused(result)
  end

  test "File.decode/2 and File.reader/2 refuse it in the footer schema" do
    bin = file(@depth, true)

    assert_refused(bounded(fn -> IpcFile.decode(bin) end))
    assert_refused(bounded(fn -> IpcFile.reader(bin) end))

    reader = {fn offset, length -> {:ok, binary_part(bin, offset, length)} end, byte_size(bin)}
    assert_refused(bounded(fn -> IpcFile.reader(reader) end))
  end

  test "metadata nested deeper than the decoder's limit is refused as well" do
    # Legal FlatBuffers, but nothing real nests 100 structs.
    assert {:error, %Arrow.DecodeError{kind: :malformed, message: message}} =
             Stream.decode(stream(100, false))

    assert message =~ "nested too deeply"
  end
end
