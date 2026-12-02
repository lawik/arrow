# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.Ipc.Metadata do
  # Boundary between Arrow's in-memory data model and the FlatBuffers-encoded
  # metadata used by the IPC stream / file formats.
  #
  # Arrow's IPC framing carries metadata (schema, record-batch descriptors,
  # dictionary-batch descriptors, message envelopes, file footers) as
  # FlatBuffers. This module is the only place that calls the generated
  # codec (Arrow.Ipc.Flatbuf) and the only one that knows how its maps
  # relate to our schema / field / type maps (Arrow, Arrow.Type). Internal:
  # exposed for Arrow.Ipc.Stream and Arrow.Ipc.File, hidden from the docs
  # along with the generated codec.
  #
  # Untrusted input: decode_message/1 and decode_footer/1 go through the
  # codec's budgeted entry points, so the work of parsing metadata is
  # bounded by its size whatever its offsets claim, and everything they
  # hand back has been decoded completely. The conversions below are total
  # over what the codec can return (absent tables, unknown enum values and
  # union variants included): whatever the bytes, the only exception that
  # leaves this module on the decode side is Arrow.DecodeError.
  #
  # Strings: FlatBuffers does not check that its strings are UTF-8, and
  # this library hands field names, metadata keys and timezones out as
  # Elixir strings. They are checked here in both directions: decoding a
  # schema with a name that is not UTF-8 raises Arrow.DecodeError (kind
  # :malformed), encoding one raises ArgumentError. Metadata *values* are
  # passed through as bytes: producers do put binary data there (the
  # serialized metadata of an extension type, say), and Arrow C++ and
  # pyarrow read and write it.
  #
  # Type coverage: every Tier 1 + Tier 2 logical type plus LargeUtf8,
  # LargeBinary, LargeList, and Interval. The remaining variants
  # (LargeListView, ListView, BinaryView, Utf8View, RunEndEncoded, Union,
  # and Float16) raise Arrow.DecodeError (kind :unsupported).
  @moduledoc false

  alias Arrow.Ipc.{Body, Compression, Flatbuf}

  @version :V5

  @typedoc "A decoded `Message` table."
  @type message :: Flatbuf.message_t()

  @typedoc "A file footer Block: where one message lies in the file."
  @type block :: %{offset: integer(), metaDataLength: integer(), bodyLength: integer()}

  @typedoc "The plain content of a `RecordBatch` table."
  @type descriptors :: %{
          length: integer(),
          nodes: [Body.node_desc()],
          buffers: [Body.buffer_desc()],
          compression: Compression.compression()
        }

  ## ---------------------------------------------------------------------
  ## Message
  ## ---------------------------------------------------------------------

  @doc """
  Encodes a `Message` table around `header`: `{:Schema, fb_schema}` (see
  `schema_to_fb/1`), `{:RecordBatch, map}` or `{:DictionaryBatch, map}`.
  """
  @spec encode_message({atom(), map()}, non_neg_integer()) :: binary()
  def encode_message({_variant, _table} = header, body_length) do
    encoded!(
      Flatbuf.encode_message(%{version: @version, header: header, bodyLength: body_length})
    )
  end

  @doc """
  Decodes the metadata of one message. Raises `Arrow.DecodeError` (kind
  `:malformed`) for bytes that are not a `Message` buffer, including one
  whose tables are nested or shared beyond what its size justifies.
  """
  @spec decode_message(binary()) :: message()
  def decode_message(metadata) when is_binary(metadata),
    do: decoded!(Flatbuf.decode_message(metadata), "message metadata")

  ## ---------------------------------------------------------------------
  ## Footer
  ## ---------------------------------------------------------------------

  @doc """
  Encodes a file `Footer` table.
  """
  @spec encode_footer(Arrow.schema(), [block()], [block()]) :: binary()
  def encode_footer(%{fields: _, metadata: _} = schema, dictionary_blocks, batch_blocks) do
    encoded!(
      Flatbuf.encode_footer(%{
        version: @version,
        schema: schema_to_fb(schema),
        dictionaries: dictionary_blocks,
        recordBatches: batch_blocks
      })
    )
  end

  @doc """
  Decodes a file footer into its schema and Blocks. Raises
  `Arrow.DecodeError` like `decode_message/1` and `schema_from_fb/1`.
  """
  @spec decode_footer(binary()) :: %{
          schema: Arrow.schema(),
          dictionaries: [block()],
          batches: [block()]
        }
  def decode_footer(footer) when is_binary(footer) do
    fb = decoded!(Flatbuf.decode_footer(footer), "file footer")

    %{
      schema: schema_from_fb(fb.schema),
      dictionaries: fb.dictionaries,
      batches: fb.recordBatches
    }
  end

  defp encoded!({:ok, binary}), do: binary

  defp encoded!({:error, reason}) do
    raise ArgumentError, "cannot encode IPC metadata: #{inspect(reason, limit: 10)}"
  end

  defp decoded!({:ok, table}, _what), do: table

  # Tensor and SparseTensor are left out of the generated codec.
  defp decoded!({:error, {:excluded_union_member, kind}}, _what) do
    raise Arrow.DecodeError,
      kind: :unsupported,
      message: "unsupported: #{kind} messages are out of scope for this library"
  end

  defp decoded!({:error, reason}, what) do
    raise Arrow.DecodeError, kind: :malformed, message: "malformed #{what}: " <> reason(reason)
  end

  defp reason(:budget_exceeded),
    do: "it describes more tables than its size allows (shared or repeated subtrees)"

  defp reason(:depth_exceeded), do: "its tables are nested too deeply"
  defp reason({:malformed_buffer, _exception}), do: "not a valid FlatBuffers buffer"
  defp reason(other), do: inspect(other, limit: 10)

  ## ---------------------------------------------------------------------
  ## RecordBatch
  ## ---------------------------------------------------------------------

  @doc """
  Extracts the plain `length` / `nodes` / `buffers` descriptors and the
  body compression from a decoded `RecordBatch` table (alone in a message,
  or the `data` of a DictionaryBatch).

  Raises `Arrow.DecodeError` (kind `:malformed`) when there is no such
  table.
  """
  @spec record_batch_descriptors(Flatbuf.record_batch_t() | nil) :: descriptors()
  def record_batch_descriptors(%{length: length, nodes: nodes, buffers: buffers} = fb) do
    %{length: length, nodes: nodes, buffers: buffers, compression: fb.compression}
  end

  def record_batch_descriptors(nil), do: malformed!("DictionaryBatch without data")

  ## ---------------------------------------------------------------------
  ## Schema ↔ FB
  ## ---------------------------------------------------------------------

  @doc """
  Converts a `t:Arrow.schema/0` to the map the codec builds a `Schema`
  table from, for the header of a Schema message.
  """
  @spec schema_to_fb(Arrow.schema()) :: map()
  def schema_to_fb(%{fields: fields, metadata: metadata}) do
    %{
      endianness: :Little,
      fields: Enum.map(fields, &to_fb_field/1),
      custom_metadata: metadata_to_fb(metadata),
      features: []
    }
  end

  @doc """
  Converts a decoded `Schema` table (of a Schema message or a file
  footer) to a `t:Arrow.schema/0`. Raises `Arrow.DecodeError`: kind
  `:unsupported` for a big-endian schema or a type outside the data
  model, kind `:malformed` for a missing table or an invalid value.
  """
  @spec schema_from_fb(Flatbuf.schema_t() | nil) :: Arrow.schema()
  def schema_from_fb(%{endianness: :Big}) do
    unsupported!("big-endian schema (buffer contents would require byte-swapping)")
  end

  def schema_from_fb(%{endianness: :Little, fields: fields, custom_metadata: cm}) do
    %{fields: Enum.map(fields, &from_fb_field/1), metadata: metadata_from_fb(cm)}
  end

  def schema_from_fb(%{endianness: nil}), do: malformed!("schema with an unknown endianness")
  def schema_from_fb(nil), do: malformed!("missing schema")

  ## ---------------------------------------------------------------------
  ## Field ↔ FB
  ## ---------------------------------------------------------------------

  defp to_fb_field(%{name: _, type: _} = f) do
    %{
      name: encodable!(f.name, "field name"),
      nullable: f.nullable,
      type: type_to_fb(f.type),
      dictionary: dictionary_to_fb(f.dictionary),
      children: Enum.map(f.children, &to_fb_field/1),
      custom_metadata: metadata_to_fb(f.metadata)
    }
  end

  defp from_fb_field(f) do
    %{
      name: utf8!(f.name || "", "field name"),
      nullable: f.nullable,
      type: type_from_fb(f.type),
      dictionary: dictionary_from_fb(f.dictionary),
      children: Enum.map(f.children, &from_fb_field/1),
      metadata: metadata_from_fb(f.custom_metadata)
    }
  end

  defp dictionary_to_fb(nil), do: nil

  defp dictionary_to_fb(%{id: _, index_type: _} = d) do
    %{
      id: d.id,
      indexType: %{bitWidth: d.index_type.bit_width, is_signed: d.index_type.signed},
      isOrdered: d.is_ordered
    }
  end

  defp dictionary_from_fb(nil), do: nil

  # Per Schema.fbs, an absent indexType means signed 32-bit indices.
  defp dictionary_from_fb(%{indexType: nil} = d),
    do: %{
      id: d.id,
      index_type: %{name: :int, bit_width: 32, signed: true},
      is_ordered: d.isOrdered
    }

  defp dictionary_from_fb(%{indexType: %{bitWidth: bw, is_signed: signed}} = d),
    do: %{
      id: d.id,
      index_type: %{name: :int, bit_width: bw, signed: signed},
      is_ordered: d.isOrdered
    }

  ## ---------------------------------------------------------------------
  ## Type ↔ FB
  ## ---------------------------------------------------------------------

  defp type_to_fb(%{name: :null}), do: {:Null, %{}}
  defp type_to_fb(%{name: :bool}), do: {:Bool, %{}}

  defp type_to_fb(%{name: :int, bit_width: bw, signed: signed}) do
    {:Int, %{bitWidth: bw, is_signed: signed}}
  end

  defp type_to_fb(%{name: :floating_point, precision: :single}),
    do: {:FloatingPoint, %{precision: :SINGLE}}

  defp type_to_fb(%{name: :floating_point, precision: :double}),
    do: {:FloatingPoint, %{precision: :DOUBLE}}

  defp type_to_fb(%{name: :utf8}), do: {:Utf8, %{}}
  defp type_to_fb(%{name: :binary}), do: {:Binary, %{}}

  defp type_to_fb(%{name: :date, unit: :day}), do: {:Date, %{unit: :DAY}}
  defp type_to_fb(%{name: :date, unit: :millisecond}), do: {:Date, %{unit: :MILLISECOND}}

  defp type_to_fb(%{name: :time, bit_width: bw, unit: u}) do
    {:Time, %{bitWidth: bw, unit: fb_time_unit(u)}}
  end

  defp type_to_fb(%{name: :timestamp, unit: u, timezone: tz}) do
    {:Timestamp, %{unit: fb_time_unit(u), timezone: encodable!(tz || "", "timezone")}}
  end

  defp type_to_fb(%{name: :duration, unit: u}) do
    {:Duration, %{unit: fb_time_unit(u)}}
  end

  defp type_to_fb(%{name: :decimal, bit_width: bw, precision: p, scale: s}) do
    {:Decimal, %{bitWidth: bw, precision: p, scale: s}}
  end

  defp type_to_fb(%{name: :fixed_size_binary, byte_width: bw}) do
    {:FixedSizeBinary, %{byteWidth: bw}}
  end

  defp type_to_fb(%{name: :fixed_size_list, list_size: n}) do
    {:FixedSizeList, %{listSize: n}}
  end

  defp type_to_fb(%{name: :list}), do: {:List, %{}}
  defp type_to_fb(%{name: :struct}), do: {:Struct_, %{}}

  defp type_to_fb(%{name: :map, keys_sorted: ks}) do
    {:Map, %{keysSorted: ks}}
  end

  defp type_to_fb(%{name: :interval, unit: :year_month}), do: {:Interval, %{unit: :YEAR_MONTH}}
  defp type_to_fb(%{name: :interval, unit: :day_time}), do: {:Interval, %{unit: :DAY_TIME}}

  defp type_to_fb(%{name: :interval, unit: :month_day_nano}),
    do: {:Interval, %{unit: :MONTH_DAY_NANO}}

  defp type_to_fb(%{name: :large_utf8}), do: {:LargeUtf8, %{}}
  defp type_to_fb(%{name: :large_binary}), do: {:LargeBinary, %{}}
  defp type_to_fb(%{name: :large_list}), do: {:LargeList, %{}}

  # The type maps are built literally rather than through the validating
  # `Arrow.Type` constructors: parameters this library has no layout for
  # (say, a 16-bit Time) must survive schema decoding so that they are
  # reported where the data is decoded. Integer and boolean parameters are
  # always present (the codec fills in the schema defaults); an enum is
  # `nil` when its value is not one the format defines, which the
  # catch-all clause at the end reports.
  defp type_from_fb({:Null, _}), do: %{name: :null}
  defp type_from_fb({:Bool, _}), do: %{name: :bool}

  defp type_from_fb({:Int, %{bitWidth: bw, is_signed: signed}}),
    do: %{name: :int, bit_width: bw, signed: signed}

  defp type_from_fb({:FloatingPoint, %{precision: :HALF}}),
    do: unsupported!("FB type variant: FloatingPoint HALF (Float16)")

  defp type_from_fb({:FloatingPoint, %{precision: :SINGLE}}),
    do: %{name: :floating_point, precision: :single}

  defp type_from_fb({:FloatingPoint, %{precision: :DOUBLE}}),
    do: %{name: :floating_point, precision: :double}

  defp type_from_fb({:Utf8, _}), do: %{name: :utf8}
  defp type_from_fb({:Binary, _}), do: %{name: :binary}
  defp type_from_fb({:Date, %{unit: :DAY}}), do: %{name: :date, unit: :day}
  defp type_from_fb({:Date, %{unit: :MILLISECOND}}), do: %{name: :date, unit: :millisecond}

  defp type_from_fb({:Time, %{bitWidth: bw, unit: u}}) when u != nil,
    do: %{name: :time, bit_width: bw, unit: from_fb_time_unit(u)}

  defp type_from_fb({:Timestamp, %{unit: u, timezone: tz}}) when u != nil,
    do: %{
      name: :timestamp,
      unit: from_fb_time_unit(u),
      timezone: nil_if_empty(tz && utf8!(tz, "timezone"))
    }

  defp type_from_fb({:Duration, %{unit: u}}) when u != nil,
    do: %{name: :duration, unit: from_fb_time_unit(u)}

  defp type_from_fb({:Decimal, %{bitWidth: bw, precision: p, scale: s}}),
    do: %{name: :decimal, bit_width: bw, precision: p, scale: s}

  defp type_from_fb({:FixedSizeBinary, %{byteWidth: bw}}),
    do: %{name: :fixed_size_binary, byte_width: bw}

  defp type_from_fb({:FixedSizeList, %{listSize: n}}),
    do: %{name: :fixed_size_list, list_size: n}

  defp type_from_fb({:List, _}), do: %{name: :list}
  defp type_from_fb({:Struct_, _}), do: %{name: :struct}
  defp type_from_fb({:Map, %{keysSorted: ks}}), do: %{name: :map, keys_sorted: ks}

  defp type_from_fb({:Interval, %{unit: :YEAR_MONTH}}), do: %{name: :interval, unit: :year_month}
  defp type_from_fb({:Interval, %{unit: :DAY_TIME}}), do: %{name: :interval, unit: :day_time}

  defp type_from_fb({:Interval, %{unit: :MONTH_DAY_NANO}}),
    do: %{name: :interval, unit: :month_day_nano}

  defp type_from_fb({:LargeUtf8, _}), do: %{name: :large_utf8}
  defp type_from_fb({:LargeBinary, _}), do: %{name: :large_binary}
  defp type_from_fb({:LargeList, _}), do: %{name: :large_list}

  defp type_from_fb({variant, _})
       when variant in [
              :LargeListView,
              :ListView,
              :BinaryView,
              :Utf8View,
              :RunEndEncoded,
              :Union
            ],
       do: unsupported!("FB type variant: #{variant}")

  defp type_from_fb(nil), do: malformed!("field without a type")

  defp type_from_fb({:unknown_variant, id}),
    do: malformed!("field with unknown type id #{inspect(id)}")

  defp type_from_fb({variant, _}),
    do: malformed!("#{variant} type with a parameter outside its enumeration")

  ## ---------------------------------------------------------------------
  ## Enum atom mappings
  ## ---------------------------------------------------------------------

  defp fb_time_unit(:second), do: :SECOND
  defp fb_time_unit(:millisecond), do: :MILLISECOND
  defp fb_time_unit(:microsecond), do: :MICROSECOND
  defp fb_time_unit(:nanosecond), do: :NANOSECOND

  defp from_fb_time_unit(:SECOND), do: :second
  defp from_fb_time_unit(:MILLISECOND), do: :millisecond
  defp from_fb_time_unit(:MICROSECOND), do: :microsecond
  defp from_fb_time_unit(:NANOSECOND), do: :nanosecond

  ## ---------------------------------------------------------------------
  ## Metadata maps
  ## ---------------------------------------------------------------------

  defp metadata_to_fb(map) when map_size(map) == 0, do: nil

  defp metadata_to_fb(map),
    do: Enum.map(map, fn {k, v} -> %{key: encodable!(k, "metadata key"), value: v} end)

  # An absent key or value reads as the empty string, as in Arrow C++.
  defp metadata_from_fb(list) do
    Map.new(list, fn %{key: k, value: v} -> {utf8!(k || "", "metadata key"), v || ""} end)
  end

  defp utf8!(string, what) do
    if String.valid?(string, :fast_ascii),
      do: string,
      else:
        malformed!("a #{what} of the schema is not valid UTF-8: #{inspect(string, limit: 32)}")
  end

  # What is not a binary at all is left for the codec to refuse.
  defp encodable!(string, what) do
    if is_binary(string) and not String.valid?(string, :fast_ascii) do
      raise ArgumentError,
            "cannot encode: a #{what} of the schema is not valid UTF-8: " <>
              inspect(string, limit: 32)
    end

    string
  end

  ## ---------------------------------------------------------------------
  ## Misc
  ## ---------------------------------------------------------------------

  defp nil_if_empty(nil), do: nil
  defp nil_if_empty(""), do: nil
  defp nil_if_empty(s), do: s

  @spec malformed!(String.t()) :: no_return()
  defp malformed!(message), do: raise(Arrow.DecodeError, kind: :malformed, message: message)

  @spec unsupported!(String.t()) :: no_return()
  defp unsupported!(message),
    do: raise(Arrow.DecodeError, kind: :unsupported, message: "unsupported: " <> message)
end
