# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.Json.Writer do
  @moduledoc """
  Emits Arrow integration test JSON form from in-memory schema and record
  batch maps (`t:Arrow.schema/0`, `t:Arrow.record_batch/0`).

  The output is a plain Elixir map / list shape suitable for `JSON.encode!/1`.
  Numeric types whose range can exceed JSON's 2^53 limit (Int64, UInt64,
  Date64, Timestamp) are written as decimal strings, matching the reference
  C++ writer. Binary columns are written as uppercase hex strings.
  """

  alias Arrow.{Buffer, Type}

  @doc """
  Converts a schema + batches (+ optional dictionaries registry) into
  the JSON-form map.
  """
  @spec write(
          Arrow.schema(),
          [Arrow.record_batch()],
          %{optional(non_neg_integer()) => Arrow.Array.t()}
        ) :: map()
  def write(%{fields: _, metadata: _} = schema, batches, dictionaries \\ %{})
      when is_list(batches) and is_map(dictionaries) do
    base = %{
      "schema" => write_schema(schema),
      "batches" => Enum.map(batches, &write_batch(&1, schema))
    }

    if map_size(dictionaries) == 0 do
      base
    else
      Map.put(base, "dictionaries", write_dictionaries(dictionaries, schema))
    end
  end

  defp write_dictionaries(dicts, schema) do
    # Ascending id order, like the IPC encoders, so the output does not
    # depend on map iteration order.
    dicts
    |> Enum.sort_by(fn {id, _array} -> id end)
    |> Enum.map(fn {id, array} ->
      field =
        Arrow.find_by_dictionary_id(schema, id) ||
          raise(ArgumentError, "dictionary id #{id} has no referencing field")

      %{
        "id" => id,
        "data" => %{
          "count" => array_count(array),
          "columns" => [write_column(Arrow.value_field(field), array)]
        }
      }
    end)
  end

  ## ---------------------------------------------------------------------
  ## Schema
  ## ---------------------------------------------------------------------

  defp write_schema(%{fields: fields, metadata: metadata}) do
    base = %{"fields" => Enum.map(fields, &write_field/1)}
    maybe_put_metadata(base, metadata)
  end

  defp write_field(%{name: _, type: _} = f) do
    base = %{
      "name" => f.name,
      "type" => write_type(f.type),
      "nullable" => f.nullable,
      "children" => Enum.map(f.children, &write_field/1)
    }

    base
    |> maybe_put_metadata(f.metadata)
    |> maybe_put_dictionary(f.dictionary)
  end

  defp maybe_put_dictionary(map, nil), do: map

  defp maybe_put_dictionary(map, %{id: _, index_type: _} = d) do
    Map.put(map, "dictionary", %{
      "id" => d.id,
      "indexType" => write_type(d.index_type),
      "isOrdered" => d.is_ordered
    })
  end

  defp maybe_put_metadata(map, %{} = m) when map_size(m) == 0, do: map

  defp maybe_put_metadata(map, %{} = m) do
    entries = m |> Enum.sort() |> Enum.map(fn {k, v} -> %{"key" => k, "value" => v} end)
    Map.put(map, "metadata", entries)
  end

  defp write_type(%{name: :null}), do: %{"name" => "null"}
  defp write_type(%{name: :bool}), do: %{"name" => "bool"}

  defp write_type(%{name: :int, bit_width: bw, signed: signed}) do
    %{"name" => "int", "bitWidth" => bw, "isSigned" => signed}
  end

  defp write_type(%{name: :floating_point, precision: p}) do
    %{"name" => "floatingpoint", "precision" => precision_string(p)}
  end

  defp write_type(%{name: :utf8}), do: %{"name" => "utf8"}
  defp write_type(%{name: :binary}), do: %{"name" => "binary"}

  defp write_type(%{name: :date, unit: unit}) do
    %{"name" => "date", "unit" => date_unit_string(unit)}
  end

  defp write_type(%{name: :timestamp, unit: unit, timezone: tz}) do
    base = %{"name" => "timestamp", "unit" => time_unit_string(unit)}
    if tz, do: Map.put(base, "timezone", tz), else: base
  end

  defp write_type(%{name: :list}), do: %{"name" => "list"}
  defp write_type(%{name: :struct}), do: %{"name" => "struct"}

  defp write_type(%{name: :time, bit_width: bw, unit: unit}) do
    %{"name" => "time", "bitWidth" => bw, "unit" => time_unit_string(unit)}
  end

  defp write_type(%{name: :duration, unit: unit}) do
    %{"name" => "duration", "unit" => time_unit_string(unit)}
  end

  defp write_type(%{name: :fixed_size_binary, byte_width: bw}) do
    %{"name" => "fixedsizebinary", "byteWidth" => bw}
  end

  defp write_type(%{name: :fixed_size_list, list_size: n}) do
    %{"name" => "fixedsizelist", "listSize" => n}
  end

  defp write_type(%{name: :decimal, bit_width: bw, precision: p, scale: s}) do
    %{"name" => "decimal", "bitWidth" => bw, "precision" => p, "scale" => s}
  end

  defp write_type(%{name: :map, keys_sorted: ks}) do
    %{"name" => "map", "keysSorted" => ks}
  end

  defp write_type(%{name: :interval, unit: unit}) do
    %{"name" => "interval", "unit" => interval_unit_string(unit)}
  end

  defp write_type(%{name: :large_utf8}), do: %{"name" => "largeutf8"}
  defp write_type(%{name: :large_binary}), do: %{"name" => "largebinary"}
  defp write_type(%{name: :large_list}), do: %{"name" => "largelist"}

  defp interval_unit_string(:year_month), do: "YEAR_MONTH"
  defp interval_unit_string(:day_time), do: "DAY_TIME"
  defp interval_unit_string(:month_day_nano), do: "MONTH_DAY_NANO"

  defp precision_string(:single), do: "SINGLE"
  defp precision_string(:double), do: "DOUBLE"

  defp date_unit_string(:day), do: "DAY"
  defp date_unit_string(:millisecond), do: "MILLISECOND"

  defp time_unit_string(:second), do: "SECOND"
  defp time_unit_string(:millisecond), do: "MILLISECOND"
  defp time_unit_string(:microsecond), do: "MICROSECOND"
  defp time_unit_string(:nanosecond), do: "NANOSECOND"

  ## ---------------------------------------------------------------------
  ## Batches and columns
  ## ---------------------------------------------------------------------

  defp write_batch(%{length: n, columns: cols}, %{fields: fields}) do
    %{
      "count" => n,
      "columns" =>
        fields
        |> Enum.zip(cols)
        |> Enum.map(fn {field, col} -> write_column(field, col) end)
    }
  end

  defp write_column(%{dictionary: nil} = field, array) do
    base = %{"name" => field.name, "count" => array_count(array)}
    write_column_body(base, field, array)
  end

  defp write_column(
         %{dictionary: %{index_type: idx_type}} = field,
         %{dictionary_id: _, indices: indices}
       ) do
    # Emit the column body using the index type. The dictionary
    # annotation on the field stays at schema level; the column itself
    # just carries the indices.
    base = %{"name" => field.name, "count" => array_count(indices)}
    write_column_body(base, %{field | type: idx_type, dictionary: nil}, indices)
  end

  defp array_count(%{length: n}), do: n

  # Each clause dispatches on the *field's* type. Where the array carries
  # a type of its own it must be of the same kind (`type.name`) as the
  # field's; a mismatched column is a FunctionClauseError.

  ## ----- Null -----
  defp write_column_body(base, %{type: %{name: :null}}, %{type: %{name: :null}}) do
    base
  end

  ## ----- Bool -----
  defp write_column_body(base, %{type: %{name: :bool}}, %{type: %{name: :bool}} = a) do
    base
    |> Map.put("VALIDITY", validity_list(a.validity, a.length))
    |> Map.put("DATA", Buffer.unpack_bools(a.values, nil, a.length))
  end

  ## ----- Int -----
  # Any array with a `values` buffer is accepted and read as the field's
  # integer type.
  defp write_column_body(base, %{type: %{name: :int} = t}, array) do
    put_integer_data(base, t, array)
  end

  ## ----- Float -----
  defp write_column_body(base, %{type: %{name: :floating_point} = t}, array) do
    values = Buffer.unpack_primitive(array.values, Type.primitive_kind(t), array.length)
    validity = validity_list(array.validity, array.length)

    # JSON numbers cannot be NaN or infinite and the format has no other
    # spelling for them. Behind a null they are just the placeholder and
    # are written as 0.0; in a valid slot there is nothing to write.
    data =
      if Enum.any?(values, &is_atom/1),
        do: finite_floats!(values, validity, base["name"], 0),
        else: values

    base
    |> Map.put("VALIDITY", validity)
    |> Map.put("DATA", data)
  end

  ## ----- Date, Time, Timestamp, Duration: one integer per slot -----
  defp write_column_body(base, %{type: %{name: name} = t}, %{type: %{name: name}} = a)
       when name in [:date, :time, :timestamp, :duration] do
    put_integer_data(base, t, a)
  end

  ## ----- Utf8 / LargeUtf8 -----
  defp write_column_body(base, %{type: %{name: name}}, %{type: %{name: name}} = a)
       when name in [:utf8, :large_utf8] do
    {offsets, strings} = offsets_and_slices(name, a)

    base
    |> Map.put("VALIDITY", validity_list(a.validity, a.length))
    |> Map.put("OFFSET", offsets)
    |> Map.put("DATA", strings)
  end

  ## ----- Binary / LargeBinary -----
  defp write_column_body(base, %{type: %{name: name}}, %{type: %{name: name}} = a)
       when name in [:binary, :large_binary] do
    {offsets, chunks} = offsets_and_slices(name, a)

    base
    |> Map.put("VALIDITY", validity_list(a.validity, a.length))
    |> Map.put("OFFSET", offsets)
    |> Map.put("DATA", Enum.map(chunks, &Base.encode16/1))
  end

  ## ----- List / Map (child is the entries struct) -----
  defp write_column_body(
         base,
         %{type: %{name: name}, children: [child_field]},
         %{type: %{name: name}} = a
       )
       when name in [:list, :map] do
    offsets = Buffer.unpack_int32_offsets(a.offsets, a.length)
    child_column = write_column(child_field, a.values)

    base
    |> Map.put("VALIDITY", validity_list(a.validity, a.length))
    |> Map.put("OFFSET", offsets)
    |> Map.put("children", [child_column])
  end

  ## ----- LargeList -----
  defp write_column_body(
         base,
         %{type: %{name: :large_list}, children: [child_field]},
         %{type: %{name: :large_list}} = a
       ) do
    offsets = Buffer.unpack_int64_offsets(a.offsets, a.length)
    child_column = write_column(child_field, a.values)

    base
    |> Map.put("VALIDITY", validity_list(a.validity, a.length))
    |> Map.put("OFFSET", Enum.map(offsets, &Integer.to_string/1))
    |> Map.put("children", [child_column])
  end

  ## ----- Struct -----
  defp write_column_body(
         base,
         %{type: %{name: :struct}, children: child_fields},
         %{type: %{name: :struct}} = a
       ) do
    children =
      child_fields
      |> Enum.zip(a.children)
      |> Enum.map(fn {f, c} -> write_column(f, c) end)

    base
    |> Map.put("VALIDITY", validity_list(a.validity, a.length))
    |> Map.put("children", children)
  end

  ## ----- FixedSizeBinary -----
  defp write_column_body(
         base,
         %{type: %{name: :fixed_size_binary, byte_width: bw}},
         %{type: %{name: :fixed_size_binary}} = a
       ) do
    # Bound by a.length: a foreign values buffer may carry trailing
    # padding beyond the last slot.
    values = binary_part(a.values, 0, a.length * bw)

    data =
      for <<slot::binary-size(^bw) <- values>>, do: Base.encode16(slot)

    base
    |> Map.put("VALIDITY", validity_list(a.validity, a.length))
    |> Map.put("DATA", data)
  end

  ## ----- FixedSizeList -----
  defp write_column_body(
         base,
         %{type: %{name: :fixed_size_list}, children: [child_field]},
         %{type: %{name: :fixed_size_list}} = a
       ) do
    child_column = write_column(child_field, a.values)

    base
    |> Map.put("VALIDITY", validity_list(a.validity, a.length))
    |> Map.put("children", [child_column])
  end

  ## ----- Decimal{32,64,128,256} -----
  defp write_column_body(base, %{type: %{name: :decimal, bit_width: bw} = t}, array)
       when bw in [32, 64, 128, 256] do
    values = Buffer.unpack_primitive(array.values, Type.primitive_kind(t), array.length)

    base
    |> Map.put("VALIDITY", validity_list(array.validity, array.length))
    |> Map.put("DATA", Enum.map(values, &Integer.to_string/1))
  end

  ## ----- Interval -----
  defp write_column_body(
         base,
         %{type: %{name: :interval, unit: unit} = t},
         %{type: %{name: :interval, unit: unit}} = a
       ) do
    case unit do
      :year_month ->
        put_integer_data(base, t, a)

      :day_time ->
        base
        |> Map.put("VALIDITY", validity_list(a.validity, a.length))
        |> Map.put("DATA", unpack_day_time(a.values, a.length))

      :month_day_nano ->
        base
        |> Map.put("VALIDITY", validity_list(a.validity, a.length))
        |> Map.put("DATA", unpack_month_day_nano(a.values, a.length))
    end
  end

  # One integer per slot, at the width `Type.primitive_kind/1` gives for
  # the field's type. 64-bit values are written as decimal strings.
  defp put_integer_data(base, type, array) do
    kind = Type.primitive_kind(type)
    values = Buffer.unpack_primitive(array.values, kind, array.length)

    data =
      if kind in [:int64, :uint64], do: Enum.map(values, &Integer.to_string/1), else: values

    base
    |> Map.put("VALIDITY", validity_list(array.validity, array.length))
    |> Map.put("DATA", data)
  end

  # 64-bit offsets are written as decimal strings.
  defp offsets_and_slices(name, a) when name in [:utf8, :binary] do
    {Buffer.unpack_int32_offsets(a.offsets, a.length),
     Buffer.slice_variable(a.offsets, a.values, a.length)}
  end

  defp offsets_and_slices(name, a) when name in [:large_utf8, :large_binary] do
    offsets = Buffer.unpack_int64_offsets(a.offsets, a.length)

    {Enum.map(offsets, &Integer.to_string/1),
     Buffer.slice_variable_large(a.offsets, a.values, a.length)}
  end

  defp finite_floats!([v | values], [_ | validity], name, i) when is_float(v),
    do: [v | finite_floats!(values, validity, name, i + 1)]

  defp finite_floats!([_ | values], [0 | validity], name, i),
    do: [0.0 | finite_floats!(values, validity, name, i + 1)]

  defp finite_floats!([], [], _name, _i), do: []

  defp finite_floats!([v | _], _validity, name, i) do
    raise ArgumentError,
          "column #{inspect(name)} slot #{i}: #{inspect(v)} has no representation in the " <>
            "Arrow integration JSON format, whose floats are JSON numbers"
  end

  defp unpack_day_time(_binary, 0), do: []

  defp unpack_day_time(binary, length) when length > 0 do
    do_unpack_day_time(binary, length, [])
  end

  defp do_unpack_day_time(_binary, 0, acc), do: Enum.reverse(acc)

  defp do_unpack_day_time(
         <<d::little-signed-32, m::little-signed-32, rest::binary>>,
         n,
         acc
       ) do
    do_unpack_day_time(rest, n - 1, [%{"days" => d, "milliseconds" => m} | acc])
  end

  defp unpack_month_day_nano(_binary, 0), do: []

  defp unpack_month_day_nano(binary, length) when length > 0 do
    do_unpack_month_day_nano(binary, length, [])
  end

  defp do_unpack_month_day_nano(_binary, 0, acc), do: Enum.reverse(acc)

  defp do_unpack_month_day_nano(
         <<m::little-signed-32, d::little-signed-32, n::little-signed-64, rest::binary>>,
         count,
         acc
       ) do
    entry = %{"months" => m, "days" => d, "nanoseconds" => n}
    do_unpack_month_day_nano(rest, count - 1, [entry | acc])
  end

  ## ---------------------------------------------------------------------
  ## Helpers
  ## ---------------------------------------------------------------------

  defp validity_list(nil, length), do: List.duplicate(1, length)
  defp validity_list(bitmap, length), do: Buffer.unpack_validity(bitmap, length)
end
