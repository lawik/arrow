# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.Json.Reader do
  @moduledoc """
  Parses Arrow integration test JSON into the in-memory data model.

  The JSON form is canonical: every value is a `0`/`1` int (validity), a number,
  or a string. Integer-typed columns that don't fit in a JSON number losslessly
  (Int64, UInt64, Date64, Timestamp) are encoded as decimal strings — this
  reader accepts both. Binary columns are hex-encoded strings. Floating
  point columns are JSON numbers; the format cannot represent NaN or the
  infinities.
  """

  alias Arrow.{Buffer, Type}

  @doc """
  Parses a decoded JSON map into `{:ok, %{schema:, dictionaries:,
  batches:}}` or `{:error, %Arrow.DecodeError{}}`.
  """
  @spec read(map()) ::
          {:ok,
           %{
             schema: Arrow.schema(),
             dictionaries: %{optional(non_neg_integer()) => Arrow.Array.t()},
             batches: [Arrow.record_batch()]
           }}
          | {:error, Arrow.DecodeError.t()}
  def read(%{"schema" => schema_map} = doc) do
    schema = read_schema(schema_map)
    dictionaries = doc |> Map.get("dictionaries", []) |> read_dictionaries(schema)
    batches = doc |> Map.get("batches", []) |> Enum.map(&read_batch(&1, schema))

    {:ok, %{schema: schema, dictionaries: dictionaries, batches: batches}}
  rescue
    e in Arrow.DecodeError ->
      {:error, e}

    e in [MatchError, FunctionClauseError, ArgumentError] ->
      {:error,
       %Arrow.DecodeError{
         kind: :malformed,
         message: "malformed or truncated input: " <> Exception.message(e)
       }}
  end

  def read(_) do
    {:error, %Arrow.DecodeError{kind: :malformed, message: "JSON document has no \"schema\" key"}}
  end

  ## ---------------------------------------------------------------------
  ## Schema
  ## ---------------------------------------------------------------------

  defp read_schema(%{"fields" => fields} = map) do
    %{
      fields: Enum.map(fields, &read_field/1),
      metadata: read_metadata(map["metadata"])
    }
  end

  defp read_field(%{"name" => name, "type" => type_map} = map) do
    %{
      name: name,
      type: read_type(type_map),
      nullable: Map.get(map, "nullable", true),
      children: map |> Map.get("children", []) |> Enum.map(&read_field/1),
      metadata: read_metadata(map["metadata"]),
      dictionary: read_dictionary_annotation(map["dictionary"])
    }
  end

  defp read_dictionary_annotation(nil), do: nil

  defp read_dictionary_annotation(%{"id" => id, "indexType" => idx_type_map} = m) do
    %{
      id: id,
      index_type: read_type(idx_type_map),
      is_ordered: Map.get(m, "isOrdered", false)
    }
  end

  defp read_metadata(nil), do: %{}
  defp read_metadata([]), do: %{}

  defp read_metadata(list) when is_list(list) do
    Map.new(list, fn %{"key" => k, "value" => v} -> {k, v} end)
  end

  # The type maps are built literally rather than through the validating
  # `Arrow.Type` constructors, so that a document with out-of-range
  # parameters is reported exactly as before: where its data is read.
  defp read_type(%{"name" => "null"}), do: %{name: :null}
  defp read_type(%{"name" => "bool"}), do: %{name: :bool}

  defp read_type(%{"name" => "int", "bitWidth" => bw, "isSigned" => signed}) do
    %{name: :int, bit_width: bw, signed: signed}
  end

  defp read_type(%{"name" => "floatingpoint", "precision" => "HALF"}) do
    raise Arrow.DecodeError,
      kind: :unsupported,
      message: "unsupported type: floatingpoint HALF (supported: SINGLE, DOUBLE)"
  end

  defp read_type(%{"name" => "floatingpoint", "precision" => p}) do
    %{name: :floating_point, precision: precision_atom(p)}
  end

  defp read_type(%{"name" => "utf8"}), do: %{name: :utf8}
  defp read_type(%{"name" => "binary"}), do: %{name: :binary}

  defp read_type(%{"name" => "date", "unit" => unit}) do
    %{name: :date, unit: date_unit_atom(unit)}
  end

  defp read_type(%{"name" => "timestamp"} = m) do
    %{name: :timestamp, unit: time_unit_atom(m["unit"]), timezone: m["timezone"]}
  end

  defp read_type(%{"name" => "list"}), do: %{name: :list}
  defp read_type(%{"name" => "struct"}), do: %{name: :struct}

  defp read_type(%{"name" => "time", "bitWidth" => bw, "unit" => unit}) when bw in [32, 64] do
    %{name: :time, bit_width: bw, unit: time_unit_atom(unit)}
  end

  defp read_type(%{"name" => "duration", "unit" => unit}) do
    %{name: :duration, unit: time_unit_atom(unit)}
  end

  defp read_type(%{"name" => "fixedsizebinary", "byteWidth" => bw}) do
    %{name: :fixed_size_binary, byte_width: bw}
  end

  defp read_type(%{"name" => "fixedsizelist", "listSize" => n}) do
    %{name: :fixed_size_list, list_size: n}
  end

  defp read_type(%{"name" => "decimal", "precision" => p, "scale" => s} = m) do
    bw = Map.get(m, "bitWidth", 128)

    if bw not in [32, 64, 128, 256] do
      raise Arrow.DecodeError,
        kind: :unsupported,
        message: "unsupported type: decimal#{bw} (supported: 32, 64, 128, 256)"
    end

    %{name: :decimal, bit_width: bw, precision: p, scale: s}
  end

  defp read_type(%{"name" => "map"} = m) do
    %{name: :map, keys_sorted: Map.get(m, "keysSorted", false)}
  end

  defp read_type(%{"name" => "interval", "unit" => unit}) do
    %{name: :interval, unit: interval_unit_atom(unit)}
  end

  defp read_type(%{"name" => "largeutf8"}), do: %{name: :large_utf8}
  defp read_type(%{"name" => "largebinary"}), do: %{name: :large_binary}
  defp read_type(%{"name" => "largelist"}), do: %{name: :large_list}

  defp read_type(other) do
    raise Arrow.DecodeError, kind: :unsupported, message: "unsupported type: #{inspect(other)}"
  end

  defp precision_atom("SINGLE"), do: :single
  defp precision_atom("DOUBLE"), do: :double

  defp date_unit_atom("DAY"), do: :day
  defp date_unit_atom("MILLISECOND"), do: :millisecond

  defp time_unit_atom("SECOND"), do: :second
  defp time_unit_atom("MILLISECOND"), do: :millisecond
  defp time_unit_atom("MICROSECOND"), do: :microsecond
  defp time_unit_atom("NANOSECOND"), do: :nanosecond

  defp interval_unit_atom("YEAR_MONTH"), do: :year_month
  defp interval_unit_atom("DAY_TIME"), do: :day_time
  defp interval_unit_atom("MONTH_DAY_NANO"), do: :month_day_nano

  ## ---------------------------------------------------------------------
  ## Batches and columns
  ## ---------------------------------------------------------------------

  defp read_dictionaries([], _schema), do: %{}

  defp read_dictionaries(list, %{fields: _} = schema) when is_list(list) do
    Map.new(list, fn %{"id" => id, "data" => %{"count" => count, "columns" => [col]}} ->
      field =
        Arrow.find_by_dictionary_id(schema, id) ||
          raise(Arrow.DecodeError,
            kind: :malformed,
            message: "dictionary id #{id} has no referencing field"
          )

      {id, read_column(col, Arrow.value_field(field), count)}
    end)
  end

  defp read_batch(%{"count" => count, "columns" => cols}, %{fields: fields} = schema) do
    if length(cols) != length(fields) do
      raise Arrow.DecodeError,
        kind: :malformed,
        message: "batch has #{length(cols)} columns but schema has #{length(fields)}"
    end

    columns =
      fields
      |> Enum.zip(cols)
      |> Enum.map(fn {field, col} -> read_column(col, field, count) end)

    %{schema: schema, length: count, columns: columns}
  end

  defp read_column(col, %{dictionary: nil, type: type, children: children}, batch_count) do
    count = Map.get(col, "count", batch_count)
    read_column_by_type(type, col, count, children)
  end

  defp read_column(col, %{dictionary: %{id: id, index_type: idx_type}}, batch_count) do
    # Dictionary-encoded columns store *indices* into the dictionary
    # registry. The column body is shaped exactly like a primitive int
    # column whose type is the dictionary's index_type.
    count = Map.get(col, "count", batch_count)
    indices = read_column_by_type(idx_type, col, count, [])
    %{dictionary_id: id, indices: indices}
  end

  ## ----- Null -----
  defp read_column_by_type(%{name: :null} = type, _col, count, _children) do
    %{type: type, length: count, null_count: count}
  end

  ## ----- Bool -----
  defp read_column_by_type(%{name: :bool} = type, col, count, _children) do
    {validity, null_count} = pack_validity_field(col["VALIDITY"], count)
    values = col |> Map.fetch!("DATA") |> Buffer.pack_bool_values()
    with_values(type, count, validity, null_count, values)
  end

  ## ----- Int, Date, Time, Timestamp, Duration: one integer per slot -----
  defp read_column_by_type(%{name: name} = type, col, count, _children)
       when name in [:int, :date, :time, :timestamp, :duration] do
    read_integer_column(type, col, count)
  end

  ## ----- Float -----
  defp read_column_by_type(%{name: :floating_point} = type, col, count, _children) do
    {validity, null_count} = pack_validity_field(col["VALIDITY"], count)
    kind = Type.primitive_kind(type)
    values = col |> Map.fetch!("DATA") |> Enum.map(&parse_number/1) |> Buffer.pack_primitive(kind)
    with_values(type, count, validity, null_count, values)
  end

  ## ----- Utf8 / LargeUtf8 -----
  defp read_column_by_type(%{name: name} = type, col, count, _children)
       when name in [:utf8, :large_utf8] do
    {validity, null_count} = pack_validity_field(col["VALIDITY"], count)
    data = Map.fetch!(col, "DATA")
    offsets = pack_offsets(name, Enum.map(data, &byte_size/1))
    with_offsets(type, count, validity, null_count, offsets, IO.iodata_to_binary(data))
  end

  ## ----- Binary / LargeBinary -----
  defp read_column_by_type(%{name: name} = type, col, count, _children)
       when name in [:binary, :large_binary] do
    {validity, null_count} = pack_validity_field(col["VALIDITY"], count)
    decoded = col |> Map.fetch!("DATA") |> Enum.map(&decode_hex/1)
    offsets = pack_offsets(name, Enum.map(decoded, &byte_size/1))
    with_offsets(type, count, validity, null_count, offsets, IO.iodata_to_binary(decoded))
  end

  ## ----- List / LargeList / Map (child is the entries struct) -----
  defp read_column_by_type(%{name: name} = type, col, count, [child_field])
       when name in [:list, :large_list, :map] do
    {validity, null_count} = pack_validity_field(col["VALIDITY"], count)
    raw_offsets = col |> Map.fetch!("OFFSET") |> Enum.map(&parse_integer/1)

    if length(raw_offsets) != count + 1 do
      raise Arrow.DecodeError,
        kind: :malformed,
        message:
          "#{json_type_name(name)} OFFSET must have count+1 entries " <>
            "(got #{length(raw_offsets)} for count #{count})"
    end

    offsets =
      Buffer.pack_primitive(raw_offsets, if(name == :large_list, do: :int64, else: :int32))

    [child_col] = Map.fetch!(col, "children")
    child_count = List.last(raw_offsets)
    child_array = read_column(child_col, child_field, child_count)
    with_offsets(type, count, validity, null_count, offsets, child_array)
  end

  ## ----- Struct -----
  defp read_column_by_type(%{name: :struct} = type, col, count, child_fields) do
    {validity, null_count} = pack_validity_field(col["VALIDITY"], count)
    child_cols = Map.fetch!(col, "children")

    if length(child_cols) != length(child_fields) do
      raise Arrow.DecodeError,
        kind: :malformed,
        message:
          "struct has #{length(child_cols)} child columns but schema has #{length(child_fields)} child fields"
    end

    children =
      child_fields
      |> Enum.zip(child_cols)
      |> Enum.map(fn {f, c} -> read_column(c, f, count) end)

    %{
      type: type,
      length: count,
      null_count: null_count,
      validity: validity,
      children: children
    }
  end

  ## ----- FixedSizeBinary -----
  defp read_column_by_type(%{name: :fixed_size_binary, byte_width: bw} = type, col, count, _) do
    {validity, null_count} = pack_validity_field(col["VALIDITY"], count)
    chunks = col |> Map.fetch!("DATA") |> Enum.map(&decode_fixed_hex(&1, bw))
    with_values(type, count, validity, null_count, IO.iodata_to_binary(chunks))
  end

  ## ----- FixedSizeList -----
  defp read_column_by_type(%{name: :fixed_size_list, list_size: n} = type, col, count, [
         child_field
       ]) do
    {validity, null_count} = pack_validity_field(col["VALIDITY"], count)
    [child_col] = Map.fetch!(col, "children")
    child_count = count * n
    child_array = read_column(child_col, child_field, child_count)
    with_values(type, count, validity, null_count, child_array)
  end

  ## ----- Decimal{32,64,128,256} -----
  defp read_column_by_type(%{name: :decimal, bit_width: bw} = type, col, count, _children)
       when bw in [32, 64, 128, 256] do
    read_integer_column(type, col, count)
  end

  ## ----- Interval -----
  defp read_column_by_type(%{name: :interval, unit: :year_month} = type, col, count, _children) do
    read_integer_column(type, col, count)
  end

  defp read_column_by_type(%{name: :interval, unit: :day_time} = type, col, count, _children) do
    {validity, null_count} = pack_validity_field(col["VALIDITY"], count)

    values =
      col
      |> Map.fetch!("DATA")
      |> Enum.reduce(<<>>, fn entry, acc ->
        d = parse_integer(Map.fetch!(entry, "days"))
        m = parse_integer(Map.fetch!(entry, "milliseconds"))
        <<acc::binary, d::little-signed-32, m::little-signed-32>>
      end)

    with_values(type, count, validity, null_count, values)
  end

  defp read_column_by_type(%{name: :interval, unit: :month_day_nano} = type, col, count, _) do
    {validity, null_count} = pack_validity_field(col["VALIDITY"], count)

    values =
      col
      |> Map.fetch!("DATA")
      |> Enum.reduce(<<>>, fn entry, acc ->
        m = parse_integer(Map.fetch!(entry, "months"))
        d = parse_integer(Map.fetch!(entry, "days"))
        n = parse_integer(Map.fetch!(entry, "nanoseconds"))
        <<acc::binary, m::little-signed-32, d::little-signed-32, n::little-signed-64>>
      end)

    with_values(type, count, validity, null_count, values)
  end

  ## ---------------------------------------------------------------------
  ## Column helpers
  ## ---------------------------------------------------------------------

  # A column whose DATA is one integer per slot (decimals included), packed
  # at the width `Type.primitive_kind/1` gives for the type.
  defp read_integer_column(type, col, count) do
    kind = Type.primitive_kind(type)
    {validity, null_count} = pack_validity_field(col["VALIDITY"], count)

    values =
      col |> Map.fetch!("DATA") |> Enum.map(&parse_integer/1) |> Buffer.pack_primitive(kind)

    with_values(type, count, validity, null_count, values)
  end

  # `values` is a buffer, or the child array of a FixedSizeList.
  defp with_values(type, count, validity, null_count, values) do
    %{type: type, length: count, null_count: null_count, validity: validity, values: values}
  end

  # `values` is a buffer, or the child array of a List / LargeList / Map.
  defp with_offsets(type, count, validity, null_count, offsets, values) do
    %{
      type: type,
      length: count,
      null_count: null_count,
      validity: validity,
      offsets: offsets,
      values: values
    }
  end

  defp pack_offsets(name, sizes) when name in [:utf8, :binary],
    do: Buffer.pack_int32_offsets(sizes)

  defp pack_offsets(name, sizes) when name in [:large_utf8, :large_binary],
    do: Buffer.pack_int64_offsets(sizes)

  defp json_type_name(:list), do: "list"
  defp json_type_name(:large_list), do: "largelist"
  defp json_type_name(:map), do: "map"

  ## ---------------------------------------------------------------------
  ## Validity helpers
  ## ---------------------------------------------------------------------

  defp pack_validity_field(nil, _count), do: {nil, 0}

  defp pack_validity_field(flags, count) when is_list(flags) do
    if length(flags) != count do
      raise Arrow.DecodeError,
        kind: :malformed,
        message: "VALIDITY has #{length(flags)} entries but column count is #{count}"
    end

    case Buffer.pack_validity(flags) do
      # Canonicalize: when there are no nulls, drop the bitmap. Keeps the
      # in-memory representation consistent with the IPC/Body decoders and
      # with what real Arrow producers emit.
      {_bitmap, 0} -> {nil, 0}
      other -> other
    end
  end

  ## ---------------------------------------------------------------------
  ## Numeric / type tag helpers
  ## ---------------------------------------------------------------------

  defp parse_integer(v) when is_integer(v), do: v
  defp parse_integer(v) when is_binary(v), do: String.to_integer(v)

  # Float DATA is JSON numbers. The format has no representation for NaN
  # or the infinities, so there is nothing else to accept; a number
  # written as a string is tolerated.
  defp parse_number(v) when is_float(v), do: v
  defp parse_number(v) when is_integer(v), do: :erlang.float(v)

  defp parse_number(v) when is_binary(v) do
    case Float.parse(v) do
      {float, ""} -> float
      _ -> not_a_number!(v)
    end
  end

  defp parse_number(v), do: not_a_number!(v)

  @spec not_a_number!(term()) :: no_return()
  defp not_a_number!(v) do
    raise Arrow.DecodeError,
      kind: :malformed,
      message:
        "floating point DATA must be JSON numbers, got #{inspect(v)} " <>
          "(the format cannot represent NaN or infinities)"
  end

  defp decode_hex(hex) when is_binary(hex) do
    hex |> String.upcase() |> Base.decode16!()
  end

  defp decode_fixed_hex(hex, byte_width) when is_binary(hex) do
    bytes = decode_hex(hex)

    if byte_size(bytes) != byte_width do
      raise Arrow.DecodeError,
        kind: :malformed,
        message: "fixedsizebinary slot expected #{byte_width} bytes, got #{byte_size(bytes)}"
    end

    bytes
  end
end
