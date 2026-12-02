# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Mix.Tasks.Arrow.IncrementalTest do
  @moduledoc """
  `mix arrow.inspect` and `mix arrow.convert` on top of the incremental
  APIs: neither loads its input, and a failed conversion leaves nothing
  behind.
  """

  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  alias Arrow.{Array, Buffer, Type}
  alias Arrow.Ipc.File, as: IpcFile
  alias Arrow.Ipc.Stream

  @golden_stream Path.expand("../../golden/dictionary.stream", __DIR__)

  defp utf8(strings) do
    Array.new(Type.utf8(),
      length: length(strings),
      offsets: Buffer.pack_int32_offsets(Enum.map(strings, &byte_size/1)),
      values: IO.iodata_to_binary(strings)
    )
  end

  defp schema do
    Arrow.schema([
      Arrow.field("d", Type.utf8(), dictionary: Arrow.dictionary_encoding(0, Type.int8()))
    ])
  end

  defp batch(indices) do
    indices =
      Array.new(Type.int8(), length: length(indices), values: :binary.list_to_bin(indices))

    Arrow.record_batch(schema(), [Array.dictionary(0, indices)])
  end

  defp replacement_stream do
    frame = fn result -> elem(result, 0) end

    IO.iodata_to_binary([
      frame.(Stream.schema_message_frame(schema())),
      frame.(Stream.dictionary_batch_message_frame(0, utf8(["a", "b"]))),
      frame.(Stream.record_batch_message_frame(batch([0, 1]))),
      frame.(Stream.dictionary_batch_message_frame(0, utf8(["X", "Y", "Z"]))),
      frame.(Stream.record_batch_message_frame(batch([2, 1, 0]))),
      Stream.eos()
    ])
  end

  defp run(task, args), do: capture_io(fn -> Mix.Task.rerun(task, args) end)

  @tag :tmp_dir
  test "inspect summarizes a file with many batches from its footer", %{tmp_dir: tmp} do
    path = Path.join(tmp, "many.arrow")
    batches = for n <- 1..30, do: batch(List.duplicate(0, n))
    File.write!(path, IpcFile.encode_to_iodata(schema(), batches, %{0 => utf8(["a"])}))

    output = run("arrow.inspect", [path])

    assert output =~ "format: file"
    assert output =~ "batches: 30, 465 rows total"
    assert output =~ "[29] 30 rows"
    assert output =~ ~s([0] 1 values, referenced by "d")
  end

  @tag :tmp_dir
  test "inspect reads a stream whose dictionary is replaced", %{tmp_dir: tmp} do
    path = Path.join(tmp, "replaced.stream")
    File.write!(path, replacement_stream())

    output = run("arrow.inspect", [path])

    assert output =~ "format: stream"
    assert output =~ "batches: 2, 5 rows total"
    assert output =~ "[0] 3 values"
  end

  @tag :tmp_dir
  test "inspect reports a truncated stream", %{tmp_dir: tmp} do
    path = Path.join(tmp, "cut.stream")
    File.write!(path, binary_part(replacement_stream(), 0, 300))

    assert_raise Mix.Error, ~r/failed to decode .*truncated stream/, fn ->
      Mix.Task.rerun("arrow.inspect", [path])
    end
  end

  @tag :tmp_dir
  test "convert stream → stream keeps a replaced dictionary in place", %{tmp_dir: tmp} do
    in_path = Path.join(tmp, "in.stream")
    out_path = Path.join(tmp, "out.stream")
    File.write!(in_path, replacement_stream())

    output = run("arrow.convert", [in_path, out_path, "--to", "stream"])

    assert output =~ "2 batch(es), 2 dictionary(ies)"
    assert File.read!(out_path) == replacement_stream()
  end

  @tag :tmp_dir
  test "convert refuses a replaced dictionary for a file and leaves no output", %{tmp_dir: tmp} do
    in_path = Path.join(tmp, "in.stream")
    out_path = Path.join(tmp, "out.arrow")
    File.write!(in_path, replacement_stream())

    assert_raise Mix.Error, ~r/does not allow replacing a dictionary/, fn ->
      Mix.Task.rerun("arrow.convert", [in_path, out_path])
    end

    assert File.ls!(tmp) == ["in.stream"]
  end

  @tag :tmp_dir
  test "a failed conversion does not clobber an existing output", %{tmp_dir: tmp} do
    in_path = Path.join(tmp, "cut.stream")
    out_path = Path.join(tmp, "out.arrow")
    File.write!(in_path, binary_part(File.read!(@golden_stream), 0, 400))
    File.write!(out_path, "precious")

    assert_raise Mix.Error, ~r/failed to decode/, fn ->
      Mix.Task.rerun("arrow.convert", [in_path, out_path])
    end

    assert File.read!(out_path) == "precious"
    assert Enum.sort(File.ls!(tmp)) == ["cut.stream", "out.arrow"]
  end

  @tag :tmp_dir
  test "convert can rewrite a file in place", %{tmp_dir: tmp} do
    path = Path.join(tmp, "data.arrow")
    original = IpcFile.encode(schema(), [batch([0, 0])], %{0 => utf8(["a"])})
    File.write!(path, original)

    run("arrow.convert", [path, path, "--to", "file"])

    assert File.read!(path) == original
  end

  @golden_delta Path.expand("../../golden/dictionary_delta.stream", __DIR__)

  defp rows(%{dictionaries: dictionaries, batches: batches}),
    do: Enum.map(batches, &Array.to_list(hd(&1.columns), dictionaries))

  @tag :tmp_dir
  test "convert writes a dictionary that grows to a file as deltas, and back", %{tmp_dir: tmp} do
    file_path = Path.join(tmp, "delta.arrow")
    stream_path = Path.join(tmp, "delta.stream")
    expected = [["a", "b", nil, "a"], ["c", "a", "d"], ["e", nil, "b"]]

    output = run("arrow.convert", [@golden_delta, file_path])
    assert output =~ "3 batch(es), 3 dictionary(ies)"

    assert {:ok, from_file} = IpcFile.decode(File.read!(file_path), validate: :full)
    assert rows(from_file) == expected
    # Deltas, not three whole dictionaries: five values in all.
    assert Array.length(from_file.dictionaries |> Map.values() |> hd()) == 5

    run("arrow.convert", [file_path, stream_path])
    assert {:ok, from_stream} = Stream.decode(File.read!(stream_path), validate: :full)
    assert rows(from_stream) == expected

    assert run("arrow.inspect", [@golden_delta]) =~ "batches: 3, 10 rows total"
    assert run("arrow.inspect", [file_path]) =~ "5 values"
  end

  @tag :tmp_dir
  test "convert skips a dictionary that is sent again unchanged, for a file", %{tmp_dir: tmp} do
    in_path = Path.join(tmp, "again.stream")
    out_path = Path.join(tmp, "again.arrow")
    frame = fn result -> elem(result, 0) end

    File.write!(in_path, [
      frame.(Stream.schema_message_frame(schema())),
      frame.(Stream.dictionary_batch_message_frame(0, utf8(["a", "b"]))),
      frame.(Stream.record_batch_message_frame(batch([0, 1]))),
      frame.(Stream.dictionary_batch_message_frame(0, utf8(["a", "b"]))),
      frame.(Stream.record_batch_message_frame(batch([1]))),
      Stream.eos()
    ])

    run("arrow.convert", [in_path, out_path])
    assert {:ok, payload} = IpcFile.decode(File.read!(out_path))
    assert rows(payload) == [["a", "b"], ["b"]]
  end

  @tag :tmp_dir
  test "convert writes a dictionary to a file as it is when a batch needs it", %{tmp_dir: tmp} do
    in_path = Path.join(tmp, "early.stream")
    out_path = Path.join(tmp, "early.arrow")
    frame = fn result -> elem(result, 0) end

    dictionary = fn values, opts ->
      frame.(Stream.dictionary_batch_message_frame(0, utf8(values), schema(), opts))
    end

    # Replaced before any batch has used it, and again, and extended, between two batches.
    File.write!(in_path, [
      frame.(Stream.schema_message_frame(schema())),
      dictionary.(["a", "b"], []),
      dictionary.(["X", "Y", "Z"], []),
      frame.(Stream.record_batch_message_frame(batch([2, 1, 0]))),
      dictionary.(["no"], []),
      dictionary.(["X", "Y", "Z", "W"], []),
      dictionary.(["V"], delta: true),
      frame.(Stream.record_batch_message_frame(batch([4, 3, 0]))),
      dictionary.(["U"], delta: true),
      Stream.eos()
    ])

    assert run("arrow.convert", [in_path, out_path]) =~ "2 batch(es), 6 dictionary(ies)"

    assert {:ok, reader} = IpcFile.open(out_path)
    # The dictionary, what the second batch needs of it, and what came after.
    assert length(reader.dictionaries) == 3
    :ok = IpcFile.close(reader)

    assert {:ok, payload} = IpcFile.decode(File.read!(out_path), validate: :full)
    assert rows(payload) == [["Z", "Y", "X"], ["V", "W", "X"]]
    assert Array.to_list(payload.dictionaries[0]) == ["X", "Y", "Z", "W", "V", "U"]

    # A replacement of what a batch has used is still refused.
    File.write!(in_path, [
      frame.(Stream.schema_message_frame(schema())),
      dictionary.(["a", "b"], []),
      frame.(Stream.record_batch_message_frame(batch([0]))),
      dictionary.(["c"], []),
      Stream.eos()
    ])

    assert_raise Mix.Error, ~r/does not allow replacing a dictionary/, fn ->
      Mix.Task.rerun("arrow.convert", [in_path, out_path])
    end
  end

  @tag :tmp_dir
  test "convert to a file does not read a dictionary's values at every delta", %{tmp_dir: tmp} do
    in_path = Path.join(tmp, "deltas.stream")
    out_path = Path.join(tmp, "deltas.arrow")
    frame = fn result -> elem(result, 0) end
    words = fn range -> utf8(Enum.map(range, &"value #{&1}")) end
    size = 20_000
    deltas = 300

    File.write!(in_path, [
      frame.(Stream.schema_message_frame(schema())),
      frame.(Stream.dictionary_batch_message_frame(0, words.(1..size), schema())),
      for i <- 1..deltas do
        [
          frame.(Stream.record_batch_message_frame(batch([0, 1]))),
          frame.(
            Stream.dictionary_batch_message_frame(0, words.((size + i)..(size + i)), schema(),
              delta: true
            )
          )
        ]
      end,
      Stream.eos()
    ])

    {:reductions, before} = Process.info(self(), :reductions)
    assert run("arrow.convert", [in_path, out_path]) =~ "300 batch(es), 301 dictionary(ies)"
    {:reductions, after_} = Process.info(self(), :reductions)

    # Comparing the values of 20,000 strings with those before, as lists,
    # is some 400,000 reductions for each delta.
    assert after_ - before < deltas * 40_000

    assert {:ok, reader} = IpcFile.open(out_path)
    assert length(reader.dictionaries) == 301
    :ok = IpcFile.close(reader)
    assert {:ok, %{dictionaries: %{0 => dictionary}}} = IpcFile.decode(File.read!(out_path))
    assert Array.length(dictionary) == size + deltas
    assert Array.at(dictionary, size + deltas - 1) == "value #{size + deltas}"
  end
end
