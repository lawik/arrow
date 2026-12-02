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

  `--compression lz4` or `--compression zstd` compresses the record
  batch and dictionary bodies of the output (ZSTD needs OTP 28 or
  later); without it the output is not compressed, whatever the input
  was. Converting with `--to` naming the input's own format is therefore
  the way to compress or decompress a file or stream in place.

  Neither side is loaded into memory: the input is read and the output
  written one message at a time.

  The file format cannot hold a stream that replaces a dictionary
  mid-way; converting such a stream to a file fails. A dictionary that
  only grows (delta dictionaries, or a replacement that starts with the
  values it replaces) is written to a file as deltas.
  """

  use Mix.Task

  alias Arrow.Ipc.File, as: IpcFile
  alias Arrow.Ipc.Stream, as: IpcStream

  @impl Mix.Task
  def run(argv) do
    {opts, args} = OptionParser.parse!(argv, strict: [to: :string, compression: :string])

    {in_path, out_path} =
      case args do
        [in_path, out_path] ->
          {in_path, out_path}

        _ ->
          Mix.raise(
            "usage: mix arrow.convert <input> <output> [--to file|stream] " <>
              "[--compression lz4|zstd]"
          )
      end

    write_opts = write_opts(opts)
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
          convert(in_format, in_path, {out_format, write_opts}, out)
        end)
      rescue
        e in ArgumentError ->
          File.rm(tmp_path)
          Mix.raise("failed to convert #{in_path}: #{Exception.message(e)}")

        e in [Arrow.DecodeError, RuntimeError] ->
          File.rm(tmp_path)
          Mix.raise("failed to decode #{in_path}: #{Exception.message(e)}")

        # Whatever else goes wrong, nothing is left behind.
        e ->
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

  defp write_opts(opts) do
    case Keyword.get(opts, :compression) do
      nil -> []
      "none" -> []
      lz4 when lz4 in ["lz4", "lz4_frame"] -> [compression: :lz4_frame]
      "zstd" -> zstd_opts()
      other -> Mix.raise(~s(--compression must be "lz4", "zstd" or "none", got: #{other}))
    end
  end

  defp zstd_opts() do
    # Refused here, before the output is opened.
    {_head, _writer} = IpcStream.writer(Arrow.schema([]), compression: :zstd)
    [compression: :zstd]
  rescue
    e in ArgumentError -> Mix.raise(Exception.message(e))
  end

  defp opposite(:file), do: :stream
  defp opposite(:stream), do: :file

  # The conversion holds one message at a time. The input is a lazy
  # enumerable of the stream decoder's events — the lazy stream decoder
  # itself, or the same events made up from a random-access reader — and
  # each goes straight to a writer of the output format (the two have the
  # same functions), whose bytes go to the output device.

  defp convert(:file, path, out_format, out) do
    reader = ok!(IpcFile.open(path), path)

    try do
      dictionaries =
        reader
        |> IpcFile.read_dictionaries()
        |> ok!(path)
        |> Enum.sort_by(&elem(&1, 0))
        |> Enum.map(fn {id, values} -> {:dictionary, id, values} end)

      batches = Stream.map(IpcFile.stream!(reader), &{:record_batch, &1, nil})

      write_events(
        Stream.concat([[{:schema, reader.schema}], dictionaries, batches]),
        out_format,
        out
      )
    after
      IpcFile.close(reader)
    end
  end

  defp convert(:stream, path, out_format, out) do
    path
    |> File.stream!(65_536)
    |> IpcStream.stream!(max_message_size: :infinity)
    |> write_events(out_format, out)
  end

  defp write_events(events, {out_format, write_opts}, out) do
    mod = if out_format == :file, do: IpcFile, else: IpcStream

    # `dictionaries` is the registry the decoder holds anyway; the bytes
    # are the same.
    {writer, _dictionaries, counts} =
      Enum.reduce(events, {nil, %{}, %{batches: 0, dictionaries: 0}}, fn
        {:schema, schema}, {nil, dictionaries, counts} ->
          {head, writer} = mod.writer(schema, write_opts)
          write(out, head)
          {writer, dictionaries, counts}

        {:dictionary, id, values}, {writer, dictionaries, counts} ->
          {bytes, writer} = write_dictionary(mod, writer, id, values, dictionaries)
          write(out, bytes)

          {writer, Map.put(dictionaries, id, values),
           %{counts | dictionaries: counts.dictionaries + 1}}

        {:record_batch, batch, _dictionaries}, {writer, dictionaries, counts} ->
          {bytes, writer} = mod.write_batch(writer, batch)
          write(out, bytes)
          {writer, dictionaries, %{counts | batches: counts.batches + 1}}

        :end_of_stream, acc ->
          acc
      end)

    write(out, mod.finish(writer))
    counts
  end

  # A stream says "this is dictionary `id` now" as often as it likes. A
  # file can only add to a dictionary: when the new one starts with the
  # values of the one before, what was added goes in as a delta (compacted,
  # as a slice would carry all the values along). Anything else is a
  # replacement, which the file writer refuses.
  defp write_dictionary(IpcFile, writer, id, values, %{} = dictionaries)
       when is_map_key(dictionaries, id) do
    previous = Map.fetch!(dictionaries, id)
    old = Arrow.Array.length(previous)
    added = Arrow.Array.length(values) - old

    grown? =
      added >= 0 and
        Arrow.Logical.arrays_equal?(
          Arrow.Array.slice(values, 0, old),
          previous,
          dictionaries,
          dictionaries
        )

    cond do
      not grown? ->
        IpcFile.write_dictionary(writer, id, values)

      added == 0 ->
        {[], writer}

      true ->
        delta = values |> Arrow.Array.slice(old, added) |> Arrow.Array.copy()
        IpcFile.write_dictionary(writer, id, delta, delta: true)
    end
  end

  defp write_dictionary(mod, writer, id, values, _dictionaries),
    do: mod.write_dictionary(writer, id, values)

  defp write(out, iodata) do
    case :file.write(out, iodata) do
      :ok -> :ok
      {:error, reason} -> Mix.raise("cannot write the output: #{:file.format_error(reason)}")
    end
  end

  defp ok!({:ok, value}, _path), do: value

  defp ok!({:error, %Arrow.DecodeError{} = e}, path),
    do: Mix.raise("failed to decode #{path}: #{Exception.message(e)}")

  defp ok!({:error, {:io, reason}}, path),
    do: Mix.raise("failed to decode #{path}: cannot read it (#{inspect(reason)})")
end
