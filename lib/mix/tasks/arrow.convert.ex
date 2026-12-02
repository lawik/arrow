# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Mix.Tasks.Arrow.Convert do
  @shortdoc "Convert between the Arrow IPC file and stream formats"

  @moduledoc """
  Converts an Arrow IPC file to the streaming format or vice versa,
  preserving schema, record batches, and dictionaries.

      mix arrow.convert input.arrow output.stream
      mix arrow.convert input.stream output.arrow

  The input format is auto-detected: IPC files start with the `ARROW1`
  magic, anything else is decoded as a stream. The output is the
  opposite format by default; pass `--to file` or `--to stream` to
  pick explicitly (e.g. to normalize a stream to a fresh stream).
  Exits non-zero with a readable message on malformed or unsupported
  input, leaving no output file behind.

  Neither side is loaded into memory: the input is read and the output
  written one message at a time.

  The file format cannot hold a stream that replaces a dictionary
  mid-way; converting such a stream to a file fails.
  """

  use Mix.Task

  alias Arrow.Ipc.File, as: IpcFile
  alias Arrow.Ipc.Stream, as: IpcStream

  @impl Mix.Task
  def run(argv) do
    {opts, args} = OptionParser.parse!(argv, strict: [to: :string])

    {in_path, out_path} =
      case args do
        [in_path, out_path] -> {in_path, out_path}
        _ -> Mix.raise("usage: mix arrow.convert <input> <output> [--to file|stream]")
      end

    in_format = detect(in_path)
    out_format = out_format(opts, in_format)

    out_path |> Path.dirname() |> File.mkdir_p!()

    # Written beside the output and renamed once complete, so that a
    # failed conversion leaves nothing behind (and converting a file onto
    # itself works).
    tmp_path = out_path <> ".part"

    counts =
      try do
        File.open!(tmp_path, [:write, :binary, :raw], fn out ->
          convert(in_format, in_path, sink(out_format, out))
        end)
      rescue
        e in ArgumentError ->
          File.rm(tmp_path)
          Mix.raise("failed to convert #{in_path}: #{Exception.message(e)}")

        e in Mix.Error ->
          File.rm(tmp_path)
          reraise e, __STACKTRACE__
      end

    File.rename!(tmp_path, out_path)

    Mix.shell().info(
      "wrote #{out_path} (#{out_format} format, #{counts.batches} batch(es), " <>
        "#{counts.dictionaries} dictionary(ies))"
    )
  end

  defp detect(path) do
    case File.open(path, [:read, :binary], &IO.binread(&1, 8)) do
      {:ok, <<"ARROW1", 0, 0>>} -> :file
      {:ok, _other} -> :stream
      {:error, reason} -> Mix.raise("cannot read #{path}: #{:file.format_error(reason)}")
    end
  end

  defp out_format(opts, in_format) do
    case Keyword.get(opts, :to) do
      nil -> opposite(in_format)
      "file" -> :file
      "stream" -> :stream
      other -> Mix.raise(~s(--to must be "file" or "stream", got: #{other}))
    end
  end

  defp opposite(:file), do: :stream
  defp opposite(:stream), do: :file

  # The conversion holds one message at a time: the input is read through
  # a random-access reader (file) or the incremental decoder (stream), and
  # every schema, dictionary and batch goes straight to the sink, which
  # writes its frame to the output device.

  defp convert(:file, path, sink) do
    reader = ok!(IpcFile.open(path), path)

    try do
      sink = emit(sink, {:schema, reader.schema})

      sink =
        reader
        |> IpcFile.read_dictionaries()
        |> ok!(path)
        |> Enum.sort_by(&elem(&1, 0))
        |> Enum.reduce(sink, fn {id, values}, sink -> emit(sink, {:dictionary, id, values}) end)

      sink =
        Enum.reduce(0..(IpcFile.batch_count(reader) - 1)//1, sink, fn index, sink ->
          emit(sink, {:record_batch, ok!(IpcFile.read_batch(reader, index), path), nil})
        end)

      close(sink)
    after
      IpcFile.close(reader)
    end
  end

  defp convert(:stream, path, sink) do
    {decoder, sink} =
      path
      |> File.stream!(65_536)
      |> Enum.reduce({IpcStream.decoder(max_message_size: :infinity), sink}, fn chunk,
                                                                                {decoder, sink} ->
        {events, decoder} = ok!(IpcStream.feed(decoder, chunk), path)
        {decoder, Enum.reduce(events, sink, &emit(&2, &1))}
      end)

    ok!(IpcStream.finish(decoder), path)
    close(sink)
  end

  defp sink(format, out),
    do: %{format: format, out: out, writer: nil, batches: 0, dictionaries: 0}

  defp emit(%{format: :stream} = sink, {:schema, schema}) do
    {frame, _size} = IpcStream.schema_message_frame(schema)
    write(%{sink | writer: schema}, frame)
  end

  defp emit(%{format: :file} = sink, {:schema, schema}) do
    {head, writer} = IpcFile.writer(schema)
    write(%{sink | writer: writer}, head)
  end

  defp emit(%{format: :stream, writer: schema} = sink, {:dictionary, id, values}) do
    {frame, _, _} = IpcStream.dictionary_batch_message_frame(id, values, schema)
    write(%{sink | dictionaries: sink.dictionaries + 1}, frame)
  end

  defp emit(%{format: :file, writer: writer} = sink, {:dictionary, id, values}) do
    {frame, writer} = IpcFile.write_dictionary(writer, id, values)
    write(%{sink | writer: writer, dictionaries: sink.dictionaries + 1}, frame)
  end

  defp emit(%{format: :stream} = sink, {:record_batch, batch, _dictionaries}) do
    {frame, _, _} = IpcStream.record_batch_message_frame(batch)
    write(%{sink | batches: sink.batches + 1}, frame)
  end

  defp emit(%{format: :file, writer: writer} = sink, {:record_batch, batch, _dictionaries}) do
    {frame, writer} = IpcFile.write_batch(writer, batch)
    write(%{sink | writer: writer, batches: sink.batches + 1}, frame)
  end

  defp emit(sink, :end_of_stream), do: sink

  defp close(%{format: :stream} = sink), do: write(sink, IpcStream.eos())
  defp close(%{format: :file, writer: writer} = sink), do: write(sink, IpcFile.finish(writer))

  defp write(%{out: out} = sink, iodata) do
    case :file.write(out, iodata) do
      :ok -> sink
      {:error, reason} -> Mix.raise("cannot write the output: #{:file.format_error(reason)}")
    end
  end

  defp ok!(:ok, _path), do: :ok
  defp ok!({:ok, value}, _path), do: value
  defp ok!({:ok, events, decoder}, _path), do: {events, decoder}

  defp ok!({:error, %Arrow.DecodeError{} = e}, path),
    do: Mix.raise("failed to decode #{path}: #{Exception.message(e)}")

  defp ok!({:error, {:io, reason}}, path),
    do: Mix.raise("failed to decode #{path}: cannot read it (#{inspect(reason)})")
end
