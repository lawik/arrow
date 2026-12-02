# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow do
  @moduledoc """
  Pure-Elixir implementation of the [Apache Arrow](https://arrow.apache.org/)
  columnar format.

  ## Data model

  The whole data model is plain maps described by typespecs — there are no
  structs. It lives in three modules:

  - `Arrow` (this module) — schemas, fields, dictionary encodings and
    record batches.
  - `Arrow.Type` — logical types.
  - `Arrow.Array` — columnar arrays.

  The shapes defined here, with every key always present:

      # t:schema/0
      %{fields: [field], metadata: %{String.t() => String.t()}}

      # t:field/0
      %{
        name: String.t(),
        type: Arrow.Type.t(),
        nullable: boolean,
        children: [field],
        metadata: %{String.t() => String.t()},
        dictionary: dictionary_encoding | nil
      }

      # t:dictionary_encoding/0
      %{id: non_neg_integer, index_type: Arrow.Type.int_type(), is_ordered: boolean}

      # t:record_batch/0
      %{schema: schema, length: non_neg_integer, columns: [Arrow.Array.t()]}

  `schema/2`, `field/3`, `dictionary_encoding/3` and `record_batch/3` build
  these maps, filling the defaults and raising `ArgumentError` on missing
  or invalid parameters. Writing the map literal by hand is equally valid,
  provided it has exactly the keys above; it is the only form usable in a
  pattern.

  None of the maps carries a tag saying what it is; they are told apart by
  their keys. A record batch is the map with `:schema` and `:columns`; an
  array has `:type` (or `:dictionary_id`, see `Arrow.Array`); a type has
  `:name` and no `:type`.

  The rest of the library:

  - `Arrow.Ipc.Stream`, `Arrow.Ipc.File` — the IPC streaming and file
    formats.
  - `Arrow.Buffer` — encoder/decoder between Elixir values and the packed
    buffers that arrays hold.
  - `Arrow.Logical` — null-aware values and equality of arrays and batches.
  - `Arrow.Json` — Arrow integration test JSON form, used for
    cross-implementation conformance.

  ## Example

  Build a record batch from Elixir values, encode it to the IPC streaming
  format and decode it back:

      iex> schema =
      ...>   Arrow.schema([
      ...>     Arrow.field("id", Arrow.Type.int32(), nullable: false),
      ...>     Arrow.field("name", Arrow.Type.utf8())
      ...>   ])
      iex> batch =
      ...>   Arrow.record_batch(schema, [
      ...>     Arrow.Array.from_list(Arrow.Type.int32(), [1, 2, 3]),
      ...>     Arrow.Array.from_list(Arrow.Type.utf8(), ["a", nil, "c"])
      ...>   ])
      iex> stream = Arrow.Ipc.Stream.encode(schema, [batch])
      iex> {:ok, %{batches: [decoded]}} = Arrow.Ipc.Stream.decode(stream)
      iex> decoded == batch
      true
      iex> Enum.map(decoded.columns, &Arrow.Array.to_list/1)
      [[1, 2, 3], ["a", nil, "c"]]

  ## Untrusted input and memory

  The decoders are written for input that cannot be trusted: whatever the
  bytes, they return `{:error, %Arrow.DecodeError{}}` rather than raise,
  the work of parsing metadata is bounded by its size, and everything
  they return has passed `validate/2`. See "Untrusted input" in the
  README for the options that bound what a peer can make a device do
  (`:max_message_size`, `:max_rows`, `validate: :full`).

  The buffers of a decoded array are *sub-binaries* of the message (or of
  the whole binary) they were decoded from. That makes decoding free of
  copies, and it means that keeping one small column keeps all of those
  bytes in memory. Pass `copy: true` to the decoders, or call
  `Arrow.Array.copy/1` on what is kept, to detach it.
  """

  @typedoc """
  Free-form key/value metadata on a schema or a field. Keys are strings
  (the IPC encoders and decoders insist on UTF-8); values usually are,
  but the format's producers also put binary data there, and decoded
  values are passed through as the bytes they are.
  """
  @type metadata :: %{optional(String.t()) => binary()}

  @typedoc """
  Ordered list of fields plus schema-level metadata. Describes the columns
  of a record batch (or of a stream of batches).
  """
  @type schema :: %{fields: [field()], metadata: metadata()}

  @typedoc """
  A named column within a schema: its logical type, nullability, metadata,
  the child fields of a nested type (`:list`, `:large_list`,
  `:fixed_size_list`, `:struct`, `:map`), and a `t:dictionary_encoding/0`
  when the column is dictionary-encoded (`nil` otherwise).

  Dictionary encoding in Arrow is a *property of the field*, not a type:
  `type` continues to describe what the dictionary stores (e.g. `:utf8`),
  while `dictionary.index_type` describes the integer type used in record
  batches to reference dictionary entries.
  """
  @type field :: %{
          name: String.t(),
          type: Arrow.Type.t(),
          nullable: boolean(),
          children: [field()],
          metadata: metadata(),
          dictionary: dictionary_encoding() | nil
        }

  @typedoc """
  Dictionary-encoding annotation on a field.

  `id` identifies the dictionary within the IPC session — several fields
  can share one dictionary by referring to the same `id`. `index_type` is
  the integer type of the indices in a record batch column. `is_ordered`
  says the dictionary values are sorted in ascending order.
  """
  @type dictionary_encoding :: %{
          id: non_neg_integer(),
          index_type: Arrow.Type.int_type(),
          is_ordered: boolean()
        }

  @typedoc """
  A batch of columnar data: a schema, a row count, and one column per
  field. The column at position `i` belongs to the field at position `i`
  of the schema, and every column has the batch's `length`.
  """
  @type record_batch :: %{
          schema: schema(),
          length: non_neg_integer(),
          columns: [Arrow.Array.t()]
        }

  @doc """
  Builds a schema from a list of fields.

  Options:

  - `:metadata` — schema-level metadata map (default `%{}`).

      iex> Arrow.schema([Arrow.field("id", Arrow.Type.int64())], metadata: %{"k" => "v"})
      %{
        fields: [
          %{
            name: "id",
            type: %{name: :int, bit_width: 64, signed: true},
            nullable: true,
            children: [],
            metadata: %{},
            dictionary: nil
          }
        ],
        metadata: %{"k" => "v"}
      }
  """
  @spec schema([field()], metadata: metadata()) :: schema()
  def schema(fields, opts \\ []) do
    opts = Keyword.validate!(opts, metadata: %{})

    if not (is_list(fields) and Enum.all?(fields, &is_map/1)) do
      raise ArgumentError, "schema fields must be a list of field maps, got #{inspect(fields)}"
    end

    %{fields: fields, metadata: metadata!(opts[:metadata])}
  end

  @doc """
  Builds a field named `name` of logical type `type`.

  Options:

  - `:nullable` — whether the column may hold nulls (default `true`).
  - `:children` — child fields of a nested type (default `[]`).
  - `:metadata` — field-level metadata map (default `%{}`).
  - `:dictionary` — a `t:dictionary_encoding/0` when the column is
    dictionary-encoded (default `nil`).

      iex> Arrow.field("tags", Arrow.Type.list(), children: [Arrow.field("item", Arrow.Type.utf8())])
      %{
        name: "tags",
        type: %{name: :list},
        nullable: true,
        children: [
          %{name: "item", type: %{name: :utf8}, nullable: true, children: [], metadata: %{}, dictionary: nil}
        ],
        metadata: %{},
        dictionary: nil
      }
  """
  @spec field(String.t(), Arrow.Type.t(),
          nullable: boolean(),
          children: [field()],
          metadata: metadata(),
          dictionary: dictionary_encoding() | nil
        ) :: field()
  def field(name, type, opts \\ []) do
    opts = Keyword.validate!(opts, nullable: true, children: [], metadata: %{}, dictionary: nil)
    nullable = opts[:nullable]
    children = opts[:children]
    dictionary = opts[:dictionary]

    cond do
      not is_binary(name) ->
        raise ArgumentError, "field name must be a string, got #{inspect(name)}"

      not match?(%{name: type_name} when is_atom(type_name), type) ->
        raise ArgumentError, "field type must be an Arrow.Type map, got #{inspect(type)}"

      not is_boolean(nullable) ->
        raise ArgumentError, "field :nullable must be a boolean, got #{inspect(nullable)}"

      not (is_list(children) and Enum.all?(children, &is_map/1)) ->
        raise ArgumentError, "field :children must be a list of field maps"

      not (is_nil(dictionary) or match?(%{id: _, index_type: _, is_ordered: _}, dictionary)) ->
        raise ArgumentError,
              "field :dictionary must be nil or a dictionary encoding map, " <>
                "got #{inspect(dictionary)}"

      true ->
        %{
          name: name,
          type: type,
          nullable: nullable,
          children: children,
          metadata: metadata!(opts[:metadata]),
          dictionary: dictionary
        }
    end
  end

  @doc """
  Builds the dictionary-encoding annotation of a field: dictionary `id`,
  indexed by integers of `index_type` (an `:int` type, see
  `Arrow.Type.int/2`).

  Options:

  - `:is_ordered` — whether the dictionary values are sorted (default
    `false`).

      iex> Arrow.dictionary_encoding(0, Arrow.Type.int8())
      %{id: 0, index_type: %{name: :int, bit_width: 8, signed: true}, is_ordered: false}
  """
  @spec dictionary_encoding(non_neg_integer(), Arrow.Type.int_type(), is_ordered: boolean()) ::
          dictionary_encoding()
  def dictionary_encoding(id, index_type, opts \\ []) do
    opts = Keyword.validate!(opts, is_ordered: false)
    is_ordered = opts[:is_ordered]

    cond do
      not (is_integer(id) and id >= 0) ->
        raise ArgumentError, "dictionary id must be a non-negative integer, got #{inspect(id)}"

      not match?(%{name: :int, bit_width: _, signed: _}, index_type) ->
        raise ArgumentError,
              "dictionary index_type must be an :int type, got #{inspect(index_type)}"

      not is_boolean(is_ordered) ->
        raise ArgumentError,
              "dictionary :is_ordered must be a boolean, got #{inspect(is_ordered)}"

      true ->
        %{id: id, index_type: index_type, is_ordered: is_ordered}
    end
  end

  @doc """
  Builds a record batch of `columns` (one array per field of `schema`, in
  order).

  Options:

  - `:length` — the row count. Defaults to the length of the first column,
    or `0` when there are no columns.

  The columns are not checked against the schema here; `validate/2` does
  that, and the encoders call it.
  """
  @spec record_batch(schema(), [Arrow.Array.t()], length: non_neg_integer()) :: record_batch()
  def record_batch(schema, columns, opts \\ []) do
    opts = Keyword.validate!(opts, [:length])

    cond do
      not match?(%{fields: _, metadata: _}, schema) ->
        raise ArgumentError, "record batch schema must be a schema map, got #{inspect(schema)}"

      not (is_list(columns) and Enum.all?(columns, &is_map/1)) ->
        raise ArgumentError, "record batch columns must be a list of array maps"

      true ->
        %{schema: schema, length: batch_length!(opts[:length], columns), columns: columns}
    end
  end

  @doc """
  Returns the field with its `dictionary` annotation stripped — i.e. a
  field that describes the *value* type only. Used when decoding the
  contents of a `DictionaryBatch`, where the buffers carry the dictionary
  values rather than indices.
  """
  @spec value_field(field()) :: field()
  def value_field(%{dictionary: _} = field), do: %{field | dictionary: nil}

  @doc """
  Walks the field tree under `schema_or_fields` and returns the first
  field whose dictionary annotation has the given id, or `nil`.
  """
  @spec find_by_dictionary_id(schema() | [field()], non_neg_integer()) :: field() | nil
  def find_by_dictionary_id(%{fields: fields}, target), do: find_by_dictionary_id(fields, target)

  def find_by_dictionary_id(fields, target) when is_list(fields) do
    Enum.find_value(fields, fn f -> walk_for_dict(f, target) end)
  end

  defp walk_for_dict(%{dictionary: %{id: id}} = f, target) when id == target, do: f
  defp walk_for_dict(%{children: children}, target), do: find_by_dictionary_id(children, target)

  ## ---------------------------------------------------------------------
  ## Validation
  ## ---------------------------------------------------------------------

  @doc """
  Checks that a record batch (or a single array) is structurally sound.

  This is the one validation shared by both directions of the IPC codec:
  the encoders run it on every batch and raise `ArgumentError` with the
  reason, the decoders run it on everything they produce and return an
  `Arrow.DecodeError` of kind `:malformed`. Data that passes can be
  walked by `Arrow.Logical` without reading outside a buffer.

  Returns `:ok` or `{:error, reason}`, where `reason` is a string that
  names the offending column.

  ## Options

  - `:level` — `:basic` (default) or `:full`.
  - `:dictionaries` — a dictionary registry (`%{id => values_array}`).
    When given, the `:full` level checks dictionary indices against it.
  - `:field` — when validating a single array, the `t:field/0` it must
    conform to. Without it the array is only checked against its own
    `:type`.

  ## Levels

  `:basic` costs O(number of arrays), independent of the row count:

  - the batch has one column per schema field and every column has the
    batch's `length`;
  - every array has the type of its field, recursively through the
    children, including the dictionary id and index type of a
    dictionary-encoded column;
  - the type's parameters select a known physical layout;
  - struct children have the struct's length and a fixed-size list child
    has `length * list_size` slots;
  - `null_count` is within `0..length`, and a validity bitmap is present
    when it is non-zero;
  - every buffer is at least as large as `length` requires: `ceil(n / 8)`
    bytes for bitmaps, `n * width` for fixed-width values,
    `(n + 1) * 4` (or `* 8`) for offsets;
  - the first offset is non-negative and the last one lies within the
    values buffer (or child array).

  `:full` costs O(rows) and additionally checks that

  - offsets never decrease (so, with the bounds above, every slot lies
    within the values);
  - the validity bitmap has exactly `null_count` unset bits;
  - with `:dictionaries`, every non-null dictionary index is within its
    dictionary;
  - every non-null value of a `:utf8` or `:large_utf8` array is valid
    UTF-8 (the bytes under a null slot may be anything, as may the index
    under one).

  The `:basic` level does not look at values, so a `:utf8` array that
  passes it may hold bytes that are not UTF-8: `Arrow.Array.to_list/2`
  returns them as they are. Validate at `:full` (the decoders' `validate:
  :full`) before treating the values of untrusted input as strings.

      iex> schema = Arrow.schema([Arrow.field("id", Arrow.Type.int64())])
      iex> column = Arrow.Array.new(Arrow.Type.int64(), length: 1000, values: <<1::little-64>>)
      iex> Arrow.validate(Arrow.record_batch(schema, [column]))
      {:error, ~s|column 0 ("id"): values buffer is 8 bytes, 1000 slots require 8000|}
  """
  @spec validate(record_batch() | Arrow.Array.t(),
          level: :basic | :full,
          dictionaries: %{optional(non_neg_integer()) => Arrow.Array.t()} | nil,
          field: field() | nil
        ) :: :ok | {:error, String.t()}
  def validate(batch_or_array, opts \\ []) do
    {level, dictionaries, field} = validate_opts(opts)
    ctx = %{full: full_level?(level), dictionaries: dictionaries}

    case batch_or_array do
      %{schema: _, columns: _} = batch -> check_batch(batch, ctx)
      array -> check_array(array, field, ctx)
    end
  end

  @doc false
  # The physical layout of `type` together with the one number the layout
  # is parameterised by: the slot width in bytes (`:fixed_width`), the
  # offset width in bytes (`:variable_binary`, `:list`) or the list size
  # (`:fixed_size_list`). `:error` when the name is unknown or the
  # parameters select no layout (say, a 24-bit integer from foreign
  # metadata). Shared with the IPC body decoder.
  @spec physical(term()) :: {Arrow.Type.layout(), non_neg_integer() | nil} | :error
  def physical(%{name: :null}), do: {:null, nil}
  def physical(%{name: :bool}), do: {:bool, nil}

  def physical(%{name: :int, bit_width: bw, signed: signed})
      when bw in [8, 16, 32, 64] and is_boolean(signed),
      do: {:fixed_width, div(bw, 8)}

  def physical(%{name: :floating_point, precision: :single}), do: {:fixed_width, 4}
  def physical(%{name: :floating_point, precision: :double}), do: {:fixed_width, 8}
  def physical(%{name: :date, unit: :day}), do: {:fixed_width, 4}
  def physical(%{name: :date, unit: :millisecond}), do: {:fixed_width, 8}
  def physical(%{name: :time, bit_width: bw}) when bw in [32, 64], do: {:fixed_width, div(bw, 8)}
  def physical(%{name: name}) when name in [:timestamp, :duration], do: {:fixed_width, 8}
  def physical(%{name: :interval, unit: :year_month}), do: {:fixed_width, 4}
  def physical(%{name: :interval, unit: :day_time}), do: {:fixed_width, 8}
  def physical(%{name: :interval, unit: :month_day_nano}), do: {:fixed_width, 16}

  def physical(%{name: :decimal, bit_width: bw}) when bw in [32, 64, 128, 256],
    do: {:fixed_width, div(bw, 8)}

  def physical(%{name: :fixed_size_binary, byte_width: w}) when is_integer(w) and w > 0,
    do: {:fixed_width, w}

  def physical(%{name: name}) when name in [:utf8, :binary], do: {:variable_binary, 4}
  def physical(%{name: name}) when name in [:large_utf8, :large_binary], do: {:variable_binary, 8}
  def physical(%{name: name}) when name in [:list, :map], do: {:list, 4}
  def physical(%{name: :large_list}), do: {:list, 8}

  def physical(%{name: :fixed_size_list, list_size: n}) when is_integer(n) and n >= 0,
    do: {:fixed_size_list, n}

  def physical(%{name: :struct}), do: {:struct, nil}
  def physical(_type), do: :error

  defp validate_opts([]), do: {:basic, nil, nil}

  defp validate_opts(opts) do
    opts = Keyword.validate!(opts, level: :basic, dictionaries: nil, field: nil)
    {opts[:level], opts[:dictionaries], opts[:field]}
  end

  defp full_level?(:basic), do: false
  defp full_level?(:full), do: true

  defp full_level?(other),
    do: raise(ArgumentError, "validation :level must be :basic or :full, got #{inspect(other)}")

  defp check_batch(%{schema: %{fields: fields}, columns: columns, length: length}, ctx)
       when is_list(fields) and is_list(columns) do
    cond do
      not (is_integer(length) and length >= 0) ->
        {:error, "record batch length must be a non-negative integer, got #{inspect(length)}"}

      length(columns) != length(fields) ->
        {:error,
         "record batch has #{length(columns)} columns but its schema has " <>
           "#{length(fields)} fields"}

      true ->
        check_columns(columns, fields, length, ctx, 0)
    end
  end

  defp check_batch(_batch, _ctx),
    do: {:error, "expected a record batch map with :schema, :length and :columns"}

  defp check_columns([], [], _length, _ctx, _index), do: :ok

  defp check_columns([column | columns], [field | fields], length, ctx, index) do
    case check_member(column, field, length, ctx) do
      :ok -> check_columns(columns, fields, length, ctx, index + 1)
      {:error, reason} -> {:error, "column #{index}#{field_label(field)}: " <> reason}
    end
  end

  defp field_label(%{name: name}) when is_binary(name), do: " (#{inspect(name)})"
  defp field_label(_field), do: ""

  # An array that must also have exactly `length` slots: a column of a
  # batch, a member of a struct.
  defp check_member(array, field, length, ctx) do
    with :ok <- check_array(array, field, ctx) do
      case array_length(array) do
        ^length -> :ok
        other -> {:error, "has #{other} slots, expected #{length}"}
      end
    end
  end

  defp array_length(%{length: n}), do: n
  defp array_length(%{indices: %{length: n}}), do: n
  defp array_length(_array), do: nil

  defp check_array(%{dictionary_id: id, indices: indices}, field, ctx) do
    with :ok <- check_dictionary_field(field, id, indices),
         :ok <- check_indices(indices, ctx) do
      check_index_bounds(id, indices, ctx)
    end
  end

  defp check_array(%{type: type} = array, field, ctx) do
    with :ok <- check_type(type, field),
         {:ok, layout, param} <- known_physical(type),
         :ok <- check_counts(array),
         :ok <- check_validity(layout, array, ctx) do
      check_layout(layout, param, array, field, ctx)
    end
  end

  defp check_array(other, _field, _ctx),
    do: {:error, "expected an array map, got #{inspect(other, limit: 5)}"}

  defp known_physical(type) do
    case physical(type) do
      {layout, param} -> {:ok, layout, param}
      :error -> {:error, "unknown type or invalid type parameters: #{inspect(type)}"}
    end
  end

  defp check_dictionary_field(nil, _id, _indices), do: :ok

  defp check_dictionary_field(%{dictionary: %{id: field_id, index_type: index_type}}, id, indices) do
    cond do
      field_id != id ->
        {:error, "column references dictionary id #{inspect(id)}, the field declares #{field_id}"}

      not match?(%{type: ^index_type}, indices) ->
        {:error, "dictionary indices do not have the field's index type #{inspect(index_type)}"}

      true ->
        :ok
    end
  end

  defp check_dictionary_field(%{dictionary: nil}, _id, _indices),
    do: {:error, "array is dictionary-encoded but its field is not"}

  defp check_dictionary_field(field, _id, _indices), do: invalid_field(field)

  defp check_indices(%{type: %{name: :int}} = indices, ctx),
    do: nested(check_array(indices, nil, ctx), "dictionary indices")

  defp check_indices(_indices, _ctx), do: {:error, "dictionary indices must be an :int array"}

  defp check_type(_type, nil), do: :ok
  defp check_type(type, %{type: type, dictionary: nil}), do: :ok

  defp check_type(_type, %{type: _, dictionary: %{}}),
    do: {:error, "field is dictionary-encoded but the array is not"}

  defp check_type(type, %{type: field_type, dictionary: nil}) do
    {:error, "array type #{inspect(type)} does not match field type #{inspect(field_type)}"}
  end

  defp check_type(_type, field), do: invalid_field(field)

  defp invalid_field(field), do: {:error, "expected a field map, got #{inspect(field, limit: 5)}"}

  defp check_counts(%{length: n, null_count: nulls}) do
    cond do
      not (is_integer(n) and n >= 0) ->
        {:error, "array length must be a non-negative integer, got #{inspect(n)}"}

      not (is_integer(nulls) and nulls >= 0 and nulls <= n) ->
        {:error, "null_count #{inspect(nulls)} is outside 0..#{n}"}

      true ->
        :ok
    end
  end

  defp check_counts(_array), do: {:error, "array map requires :length and :null_count"}

  defp check_validity(:null, %{length: n, null_count: n}, _ctx), do: :ok

  defp check_validity(:null, %{length: n, null_count: nulls}, _ctx),
    do: {:error, "a :null array of #{n} slots must have null_count #{n}, got #{nulls}"}

  defp check_validity(_layout, %{length: n, null_count: nulls} = array, ctx) do
    case Map.get(array, :validity) do
      nil when nulls == 0 ->
        :ok

      nil ->
        {:error, "null_count is #{nulls} but there is no validity bitmap"}

      validity when is_binary(validity) and byte_size(validity) >= div(n + 7, 8) ->
        if ctx.full, do: check_null_count(validity, n, nulls), else: :ok

      validity when is_binary(validity) ->
        {:error,
         "validity bitmap is #{byte_size(validity)} bytes, #{n} slots require #{div(n + 7, 8)}"}

      other ->
        {:error, "validity must be a binary or nil, got #{inspect(other, limit: 5)}"}
    end
  end

  defp check_null_count(validity, n, nulls) do
    case n - Arrow.Buffer.count_set_bits(validity, n) do
      ^nulls -> :ok
      actual -> {:error, "null_count is #{nulls} but the validity bitmap has #{actual} nulls"}
    end
  end

  defp check_layout(:null, _param, _array, _field, _ctx), do: :ok

  defp check_layout(:bool, _param, %{length: n} = array, _field, _ctx),
    do: check_buffer(array, :values, div(n + 7, 8))

  defp check_layout(:fixed_width, width, %{length: n} = array, _field, _ctx),
    do: check_buffer(array, :values, n * width)

  defp check_layout(:variable_binary, width, array, _field, ctx) do
    with :ok <- check_buffer(array, :values, 0),
         :ok <- check_offsets(array, width, byte_size(array.values), "values bytes", ctx) do
      if ctx.full and array.type.name in [:utf8, :large_utf8],
        do: check_utf8(array, width * 8),
        else: :ok
    end
  end

  defp check_layout(:list, width, array, field, ctx) do
    child = Map.get(array, :values)

    with {:ok, child_field} <- single_child(field),
         :ok <- nested(check_array(child, child_field, ctx), "list child"),
         :ok <- check_map_entries(array.type, child) do
      check_offsets(array, width, array_length(child), "child slots", ctx)
    end
  end

  defp check_layout(:fixed_size_list, list_size, %{length: n} = array, field, ctx) do
    with {:ok, child_field} <- single_child(field) do
      nested(check_member(Map.get(array, :values), child_field, n * list_size, ctx), "list child")
    end
  end

  defp check_layout(:struct, _param, %{length: n} = array, field, ctx) do
    with {:ok, children} <- struct_children(array),
         {:ok, fields} <- member_fields(field, length(children)) do
      check_struct_members(children, fields, n, ctx, 0)
    end
  end

  # Runs after check_offsets/5 at the :full level: the offsets are known
  # to be monotonic and to lie within the values.
  #
  # The values the offsets span are checked in one pass, as one string;
  # if that is valid and every slot starts at a character boundary, every
  # slot is valid. Only when that fails are the slots looked at one by
  # one, to name the offending one — or to find that the invalid bytes
  # all lie under null slots, which may hold anything.
  defp check_utf8(%{length: 0}, _bits), do: :ok

  defp check_utf8(%{length: n, offsets: offsets, values: values} = array, bits) do
    <<first::little-signed-size(^bits), rest::binary>> = offsets
    skip = (n - 1) * div(bits, 8)
    <<_::binary-size(^skip), last::little-signed-size(^bits), _::binary>> = rest

    if String.valid?(binary_part(values, first, last - first), :fast_ascii) and
         character_boundaries?(rest, n - 1, bits, {values, last}) do
      :ok
    else
      validity = if array.null_count == 0, do: nil, else: Map.get(array, :validity)

      case invalid_utf8_slot(rest, 0, n, bits, first, {values, validity}) do
        nil -> :ok
        slot -> {:error, "the value at slot #{slot} is not valid UTF-8"}
      end
    end
  end

  # Whether none of the next `count` offsets points into the middle of a
  # character (at a continuation byte, 0b10xxxxxx). The last offset of
  # the array is not among them, and nothing starts where that one
  # points, which may be the end of the buffer.
  defp character_boundaries?(_offsets, 0, _bits, _values), do: true

  defp character_boundaries?(offsets, count, bits, {values, last} = buffer) do
    <<offset::little-signed-size(^bits), rest::binary>> = offsets

    (offset == last or Bitwise.band(:binary.at(values, offset), 0xC0) != 0x80) and
      character_boundaries?(rest, count - 1, bits, buffer)
  end

  defp invalid_utf8_slot(_offsets, n, n, _bits, _start, _buffers), do: nil

  defp invalid_utf8_slot(offsets, slot, n, bits, start, {values, validity} = buffers) do
    <<stop::little-signed-size(^bits), rest::binary>> = offsets

    if String.valid?(binary_part(values, start, stop - start), :fast_ascii) or
         not Arrow.Buffer.valid?(validity, slot) do
      invalid_utf8_slot(rest, slot + 1, n, bits, stop, buffers)
    else
      slot
    end
  end

  defp check_buffer(array, key, required) do
    case Map.get(array, key) do
      buffer when is_binary(buffer) and byte_size(buffer) >= required ->
        :ok

      buffer when is_binary(buffer) ->
        {:error,
         "#{key} buffer is #{byte_size(buffer)} bytes, #{array.length} slots require #{required}"}

      _other ->
        {:error, "#{key} must be a binary"}
    end
  end

  defp check_offsets(%{length: n} = array, width, limit, limit_label, ctx) do
    bits = width * 8
    required = (n + 1) * width

    case Map.get(array, :offsets) do
      <<first::little-signed-size(^bits), _::binary>> = offsets
      when byte_size(offsets) >= required ->
        skip = n * width
        <<_::binary-size(^skip), last::little-signed-size(^bits), _::binary>> = offsets
        check_offset_range(offsets, first, last, {n, bits}, {limit, limit_label}, ctx)

      offsets when is_binary(offsets) ->
        {:error, "offsets buffer is #{byte_size(offsets)} bytes, #{n} slots require #{required}"}

      _other ->
        {:error, "offsets must be a binary"}
    end
  end

  defp check_offset_range(offsets, first, last, {n, bits}, {limit, limit_label}, ctx) do
    cond do
      first < 0 or last < first ->
        {:error, "offsets run from #{first} to #{last}"}

      last > limit ->
        {:error, "last offset #{last} is beyond the #{limit} #{limit_label}"}

      ctx.full and not monotonic?(offsets, n + 1, bits, first) ->
        {:error, "offsets are not monotonically non-decreasing"}

      true ->
        :ok
    end
  end

  defp monotonic?(_offsets, 0, _bits, _previous), do: true

  defp monotonic?(offsets, count, bits, previous) do
    <<offset::little-signed-size(^bits), rest::binary>> = offsets
    offset >= previous and monotonic?(rest, count - 1, bits, offset)
  end

  defp single_child(nil), do: {:ok, nil}
  defp single_child(%{children: [child]}), do: {:ok, child}
  defp single_child(_field), do: {:error, "a list field must have exactly one child field"}

  defp check_map_entries(%{name: :map}, %{type: %{name: :struct}, children: [_keys, _values]}),
    do: :ok

  defp check_map_entries(%{name: :map}, _child),
    do: {:error, "the child of a :map array must be a :struct array of keys and values"}

  defp check_map_entries(_type, _child), do: :ok

  defp struct_children(%{children: children}) when is_list(children), do: {:ok, children}
  defp struct_children(_array), do: {:error, "a :struct array requires a :children list"}

  defp member_fields(nil, count), do: {:ok, List.duplicate(nil, count)}

  defp member_fields(%{children: fields}, count) when length(fields) == count, do: {:ok, fields}

  defp member_fields(%{children: fields}, count) when is_list(fields),
    do: {:error, "struct array has #{count} children, its field has #{length(fields)}"}

  defp member_fields(field, _count), do: invalid_field(field)

  defp check_struct_members([], [], _length, _ctx, _index), do: :ok

  defp check_struct_members([child | children], [field | fields], length, ctx, index) do
    case check_member(child, field, length, ctx) do
      :ok -> check_struct_members(children, fields, length, ctx, index + 1)
      {:error, reason} -> {:error, "child #{index}#{field_label(field)}: " <> reason}
    end
  end

  defp nested(:ok, _label), do: :ok
  defp nested({:error, reason}, label), do: {:error, label <> ": " <> reason}

  defp check_index_bounds(id, indices, %{full: true, dictionaries: dictionaries})
       when is_map(dictionaries) do
    case dictionaries do
      %{^id => dictionary} -> scan_indices(indices, array_length(dictionary), id)
      _ -> {:error, "no dictionary registered for id #{id}"}
    end
  end

  defp check_index_bounds(_id, _indices, _ctx), do: :ok

  defp scan_indices(%{type: type, length: n, values: values} = indices, size, id) do
    spec = {type.bit_width, type.signed, Map.get(indices, :validity)}

    case out_of_bounds_index(values, 0, n, spec, size) do
      nil ->
        :ok

      {slot, index} ->
        {:error,
         "dictionary index #{index} at slot #{slot} is out of bounds for " <>
           "dictionary id #{id} of length #{size}"}
    end
  end

  defp out_of_bounds_index(_values, n, n, _spec, _size), do: nil

  defp out_of_bounds_index(values, slot, n, {bits, signed, validity} = spec, size) do
    <<raw::little-size(^bits), rest::binary>> = values
    index = if signed and raw >= 2 ** (bits - 1), do: raw - 2 ** bits, else: raw

    if (index < 0 or index >= size) and Arrow.Buffer.valid?(validity, slot) do
      {slot, index}
    else
      out_of_bounds_index(rest, slot + 1, n, spec, size)
    end
  end

  defp metadata!(metadata) when is_map(metadata), do: metadata

  defp metadata!(metadata),
    do: raise(ArgumentError, "metadata must be a map, got #{inspect(metadata)}")

  defp batch_length!(nil, []), do: 0
  defp batch_length!(nil, [column | _]), do: Arrow.Array.length(column)
  defp batch_length!(length, _columns) when is_integer(length) and length >= 0, do: length

  defp batch_length!(length, _columns) do
    raise ArgumentError,
          "record batch :length must be a non-negative integer, got #{inspect(length)}"
  end
end
