# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Mix.Tasks.Arrow.Inspect do
  @shortdoc "Print the schema and layout of an Arrow IPC file or stream"

  @moduledoc """
  Prints a summary of an Arrow IPC file or stream: format, schema
  (field names, types, nullability), per-batch row counts, and
  dictionary sizes.

      mix arrow.inspect path/to/data.arrow

  The input is not loaded into memory. Of an IPC file only the footer,
  the metadata of each batch and the dictionaries are read; a stream is
  read through in chunks, one message at a time.

  The format is auto-detected: IPC files start with the `ARROW1`
  magic, anything else is decoded as a stream. Exits non-zero with a
  readable message on malformed or unsupported input.

  Example output:

      format: file
      schema:
        d: dictionary<utf8, indices=int8, id=0> (nullable)
      batches: 1, 6 rows total
        [0] 6 rows
      dictionaries:
        [0] 3 values, referenced by "d"
  """

  use Mix.Task

  alias Arrow.Ipc.File, as: IpcFile
  alias Arrow.Ipc.Stream, as: IpcStream

  @impl Mix.Task
  def run(argv) do
    {_opts, args} = OptionParser.parse!(argv, strict: [])

    path =
      case args do
        [path] -> path
        _ -> Mix.raise("usage: mix arrow.inspect <path>")
      end

    Mix.shell().info(render(summarize(path)))
  end

  # Gathers what `render/1` prints without decoding more than it has to
  # and without holding the file: an IPC file is summarized from its
  # footer and the metadata of each batch (no batch body is read); a
  # stream is read in chunks and each batch is dropped once counted.
  defp summarize(path) do
    case File.open(path, [:read, :binary], &IO.binread(&1, 8)) do
      {:ok, <<"ARROW1", 0, 0>>} -> summarize_file(path)
      {:ok, _other} -> summarize_stream(path)
      {:error, reason} -> Mix.raise("cannot read #{path}: #{:file.format_error(reason)}")
    end
  end

  defp summarize_file(path) do
    reader = ok!(IpcFile.open(path), path)

    try do
      rows =
        for index <- 0..(IpcFile.batch_count(reader) - 1)//1,
            do: ok!(IpcFile.batch_length(reader, index), path)

      dictionaries = ok!(IpcFile.read_dictionaries(reader), path)

      %{
        format: :file,
        schema: reader.schema,
        rows: rows,
        dictionaries:
          Map.new(dictionaries, fn {id, values} -> {id, Arrow.Array.length(values)} end)
      }
    after
      IpcFile.close(reader)
    end
  end

  defp summarize_stream(path) do
    summary = %{format: :stream, schema: nil, rows: [], dictionaries: %{}}

    {decoder, summary} =
      path
      |> File.stream!(65_536)
      |> Enum.reduce({IpcStream.decoder(max_message_size: :infinity), summary}, fn chunk,
                                                                                   {decoder,
                                                                                    summary} ->
        {events, decoder} = ok!(IpcStream.feed(decoder, chunk), path)
        {decoder, Enum.reduce(events, summary, &note/2)}
      end)

    ok!(IpcStream.finish(decoder), path)
    %{summary | rows: Enum.reverse(summary.rows)}
  end

  defp note({:schema, schema}, summary), do: %{summary | schema: schema}

  defp note({:record_batch, batch, _dictionaries}, summary),
    do: %{summary | rows: [batch.length | summary.rows]}

  defp note({:dictionary, id, values}, summary),
    do: put_in(summary.dictionaries[id], Arrow.Array.length(values))

  defp note(:end_of_stream, summary), do: summary

  defp ok!(:ok, _path), do: :ok
  defp ok!({:ok, value}, _path), do: value
  defp ok!({:ok, events, decoder}, _path), do: {events, decoder}

  defp ok!({:error, %Arrow.DecodeError{} = e}, path),
    do: Mix.raise("failed to decode #{path}: #{Exception.message(e)}")

  defp ok!({:error, {:io, reason}}, path),
    do: Mix.raise("failed to decode #{path}: cannot read it (#{inspect(reason)})")

  defp render(%{format: format, schema: schema, rows: rows, dictionaries: dicts}) do
    lines =
      ["format: #{format}", "schema:"] ++
        Enum.map(schema.fields, &"  #{field_line(&1)}") ++
        ["batches: #{length(rows)}, #{Enum.sum(rows)} rows total"] ++
        Enum.map(Enum.with_index(rows), fn {n, i} -> "  [#{i}] #{n} rows" end) ++
        dictionary_lines(schema, dicts)

    Enum.join(lines, "\n")
  end

  defp dictionary_lines(_schema, dicts) when map_size(dicts) == 0, do: []

  defp dictionary_lines(schema, dicts) do
    entries =
      dicts
      |> Enum.sort_by(fn {id, _} -> id end)
      |> Enum.map(fn {id, count} ->
        field = Arrow.find_by_dictionary_id(schema, id)
        referenced = if field, do: ~s(, referenced by "#{field.name}"), else: ""
        "  [#{id}] #{count} values#{referenced}"
      end)

    ["dictionaries:" | entries]
  end

  defp field_line(%{name: _, type: _} = f) do
    "#{f.name}: #{type_string(f)}" <> if f.nullable, do: " (nullable)", else: ""
  end

  defp type_string(%{dictionary: %{id: _, index_type: _} = d} = f) do
    values = type_string(%{f | dictionary: nil})
    indices = type_name(d.index_type, [])
    "dictionary<#{values}, indices=#{indices}, id=#{d.id}>"
  end

  defp type_string(%{type: type, children: children}),
    do: type_name(type, children)

  defp type_name(%{name: :null}, _), do: "null"
  defp type_name(%{name: :bool}, _), do: "bool"
  defp type_name(%{name: :int, bit_width: b, signed: true}, _), do: "int#{b}"
  defp type_name(%{name: :int, bit_width: b, signed: false}, _), do: "uint#{b}"
  defp type_name(%{name: :floating_point, precision: :single}, _), do: "float32"
  defp type_name(%{name: :floating_point, precision: :double}, _), do: "float64"
  defp type_name(%{name: :utf8}, _), do: "utf8"
  defp type_name(%{name: :large_utf8}, _), do: "large_utf8"
  defp type_name(%{name: :binary}, _), do: "binary"
  defp type_name(%{name: :large_binary}, _), do: "large_binary"
  defp type_name(%{name: :fixed_size_binary, byte_width: w}, _), do: "fixed_size_binary[#{w}]"
  defp type_name(%{name: :date, unit: :day}, _), do: "date32[day]"
  defp type_name(%{name: :date, unit: :millisecond}, _), do: "date64[ms]"
  defp type_name(%{name: :time, bit_width: b, unit: u}, _), do: "time#{b}[#{unit(u)}]"
  defp type_name(%{name: :timestamp, unit: u, timezone: nil}, _), do: "timestamp[#{unit(u)}]"

  defp type_name(%{name: :timestamp, unit: u, timezone: tz}, _),
    do: "timestamp[#{unit(u)}, tz=#{tz}]"

  defp type_name(%{name: :duration, unit: u}, _), do: "duration[#{unit(u)}]"
  defp type_name(%{name: :interval, unit: u}, _), do: "interval[#{u}]"

  defp type_name(%{name: :decimal, bit_width: b, precision: p, scale: s}, _),
    do: "decimal#{b}(#{p}, #{s})"

  defp type_name(%{name: :list}, [item]), do: "list<#{type_string(item)}>"
  defp type_name(%{name: :large_list}, [item]), do: "large_list<#{type_string(item)}>"

  defp type_name(%{name: :fixed_size_list, list_size: n}, [item]),
    do: "fixed_size_list<#{type_string(item)}>[#{n}]"

  defp type_name(%{name: :struct}, children),
    do: "struct<#{Enum.map_join(children, ", ", &"#{&1.name}: #{type_string(&1)}")}>"

  defp type_name(%{name: :map}, [%{children: [key, value]}]),
    do: "map<#{type_string(key)}, #{type_string(value)}>"

  # Anything unanticipated (new types, missing children) still renders.
  defp type_name(type, _children), do: inspect(type)

  defp unit(:second), do: "s"
  defp unit(:millisecond), do: "ms"
  defp unit(:microsecond), do: "us"
  defp unit(:nanosecond), do: "ns"
end
