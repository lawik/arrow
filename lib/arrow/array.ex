# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.Array do
  @moduledoc """
  Arrow columnar arrays, as plain maps.

  There is one parameterised shape rather than a struct per type: an array
  map carries its logical type under `:type` (see `Arrow.Type`) plus the
  buffers that type's physical layout calls for. Match on `type.name` (or
  on `Arrow.Type.layout/1`) to tell arrays apart.

  ## Shapes

  Every array has `:type`, `:length` (the number of slots) and
  `:null_count`. Every array except a null array also has `:validity`.
  The remaining keys depend on `Arrow.Type.layout(type)`:

  | layout             | types                                                  | keys besides `type`, `length`, `null_count`, `validity` |
  | ------------------ | ------------------------------------------------------ | ------------------------------------------- |
  | `:null`            | `:null`                                                | none, and no `validity`; `null_count == length` |
  | `:bool`            | `:bool`                                                | `values: binary` (packed LSB-first bitmap)  |
  | `:fixed_width`     | `:int`, `:floating_point`, `:date`, `:time`, `:timestamp`, `:duration`, `:interval`, `:decimal`, `:fixed_size_binary` | `values: binary` (one fixed-width little-endian element per slot) |
  | `:variable_binary` | `:utf8`, `:binary`, `:large_utf8`, `:large_binary`     | `offsets: binary`, `values: binary`         |
  | `:list`            | `:list`, `:large_list`, `:map`                         | `offsets: binary`, `values: array` (the child array) |
  | `:fixed_size_list` | `:fixed_size_list`                                     | `values: array` (the child array)           |
  | `:struct`          | `:struct`                                              | `children: [array]` (one per member)        |

  For example:

      %{type: %{name: :int, bit_width: 64, signed: true},
        length: 3,
        null_count: 1,
        # LSB-first: slots 0 and 2 valid, slot 1 null
        validity: <<0b00000101>>,
        values: <<1::little-signed-64, 0::little-signed-64, 3::little-signed-64>>}

      %{type: %{name: :null}, length: 4, null_count: 4}

  Parameters of the type — unit, timezone, precision, scale, byte width,
  list size, keys-sorted — live only in `type`; they are not repeated on
  the array.

  A dictionary-encoded column is the one shape without a `:type` key:

      %{dictionary_id: 0, indices: array}

  It is recognised by its `:dictionary_id` key. `indices` is an `:int`
  array referencing entries of a dictionary that is *not* held on the
  array: it travels as a `DictionaryBatch` in the IPC stream and is kept in
  a registry (`%{id => values_array}`) beside the batches.
  The functions that read values (`to_list/2`, `at/3`, `reduce/4`,
  `stream/2`) take that registry as an argument.

  ## Buffers

  - `validity` is the Arrow validity bitmap: bit `i` of byte `floor(i/8)`,
    bit 0 being the least-significant bit. `1` means valid, `0` means null.
    It is `nil` when there is no bitmap, which is allowed when
    `null_count == 0`.
  - `offsets` is `length + 1` little-endian integers: `int32` for `:utf8`,
    `:binary`, `:list` and `:map`; `int64` for `:large_utf8`,
    `:large_binary` and `:large_list`. Slot `i` spans
    `offsets[i]..offsets[i+1]` of `values` (bytes for the binary types,
    child slots for the list types).
  - A `:map` array's child (`values`) is a `:struct` array whose two
    children are the keys and the values.
  - A `:fixed_size_list` array's child holds `length * type.list_size`
    slots.
  - Every child of a `:struct` array has the struct's `length`.

  ## Values

  `from_list/2` builds an array from Elixir values and `to_list/2` turns
  one back into them, `nil` standing for null — there is no need to pack
  buffers and bitmaps by hand:

      iex> array = Arrow.Array.from_list(Arrow.Type.utf8(), ["a", nil, "c"])
      iex> Arrow.Array.to_list(array)
      ["a", nil, "c"]

  `at/3` reads one slot, `slice/3` takes a zero-copy range of slots,
  `reduce/4` and `stream/2` walk a column without building the whole
  list, `concat/1` joins arrays end to end, and `copy/1` detaches an
  array from the (possibly much larger) binary it was decoded from.
  `dictionary_from_list/3` dictionary-encodes a list of values.

  `:floating_point` slots that hold NaN or an infinity, which BEAM floats
  cannot represent, are the atoms `:nan`, `:infinity` and `:neg_infinity`,
  both when reading and when building.

  ## Construction from buffers

  `new/2` builds any array with a `:type`, filling `null_count: 0` and
  `validity: nil` when they are not given. `null/1` and `dictionary/2`
  build the two special shapes. Writing the map literal by hand is equally
  valid, provided it has exactly the keys listed above; it is the only
  form usable in a pattern.

      iex> Arrow.Array.new(Arrow.Type.int32(), length: 2, values: <<1::little-32, 2::little-32>>)
      %{
        type: %{name: :int, bit_width: 32, signed: true},
        length: 2,
        null_count: 0,
        validity: nil,
        values: <<1, 0, 0, 0, 2, 0, 0, 0>>
      }
  """

  import Bitwise, only: [>>>: 2, <<<: 2, &&&: 2, |||: 2]

  alias Arrow.{Buffer, Type}

  # Slots converted per step by reduce/4 and stream/2. A multiple of 8, so
  # that chunk boundaries fall on bitmap byte boundaries.
  @chunk 1024

  # The longest list to_list/2 builds out of slots that no buffer stands
  # behind (2^20 slots, 16 MB of list cells). The length of such an array
  # is just a number in its metadata.
  @max_unbacked 1_048_576

  # Types whose slot is one integer or float (`Arrow.Type.primitive_kind/1`).
  # An `:interval` is one only with unit `:year_month`; the clauses for the
  # other two units come first wherever this list is used.
  @primitive_names [
    :int,
    :floating_point,
    :date,
    :time,
    :timestamp,
    :duration,
    :decimal,
    :interval
  ]

  @typedoc "A `:null` array: only a length. Every slot is null."
  @type null_array :: %{
          type: Type.null_type(),
          length: non_neg_integer(),
          null_count: non_neg_integer()
        }

  @typedoc "A `:bool` or fixed-width array: `values` is a single packed buffer."
  @type fixed_width_array :: %{
          type:
            Type.bool_type()
            | Type.int_type()
            | Type.floating_point_type()
            | Type.fixed_size_binary_type()
            | Type.date_type()
            | Type.time_type()
            | Type.timestamp_type()
            | Type.duration_type()
            | Type.interval_type()
            | Type.decimal_type(),
          length: non_neg_integer(),
          null_count: non_neg_integer(),
          validity: binary() | nil,
          values: binary()
        }

  @typedoc "A string or bytes array: `offsets` into the `values` bytes."
  @type variable_binary_array :: %{
          type:
            Type.utf8_type()
            | Type.binary_type()
            | Type.large_utf8_type()
            | Type.large_binary_type(),
          length: non_neg_integer(),
          null_count: non_neg_integer(),
          validity: binary() | nil,
          offsets: binary(),
          values: binary()
        }

  @typedoc "A list, large list or map array: `offsets` into the child array `values`."
  @type list_array :: %{
          type: Type.list_type() | Type.large_list_type() | Type.map_type(),
          length: non_neg_integer(),
          null_count: non_neg_integer(),
          validity: binary() | nil,
          offsets: binary(),
          values: t()
        }

  @typedoc "A fixed-size list array: the child array `values`, no offsets."
  @type fixed_size_list_array :: %{
          type: Type.fixed_size_list_type(),
          length: non_neg_integer(),
          null_count: non_neg_integer(),
          validity: binary() | nil,
          values: t()
        }

  @typedoc "A struct array: one child array per member."
  @type struct_array :: %{
          type: Type.struct_type(),
          length: non_neg_integer(),
          null_count: non_neg_integer(),
          validity: binary() | nil,
          children: [t()]
        }

  @typedoc "A dictionary-encoded column: integer `indices` into dictionary `dictionary_id`."
  @type dictionary_array :: %{
          dictionary_id: non_neg_integer(),
          indices: fixed_width_array()
        }

  @type t ::
          null_array()
          | fixed_width_array()
          | variable_binary_array()
          | list_array()
          | fixed_size_list_array()
          | struct_array()
          | dictionary_array()

  @typedoc """
  Dictionary registry: dictionary id → the array of that dictionary's
  values. The functions that read values take it to resolve
  dictionary-encoded columns.
  """
  @type dictionaries :: %{optional(non_neg_integer()) => t()}

  @typedoc """
  The keys `new/2` accepts. Which of `:values`, `:offsets` and `:children`
  are required (and allowed) depends on the type's layout.
  """
  @type attrs ::
          [
            {:length, non_neg_integer()}
            | {:null_count, non_neg_integer()}
            | {:validity, binary() | nil}
            | {:offsets, binary()}
            | {:values, binary() | t()}
            | {:children, [t()]}
          ]

  @doc """
  Builds an array of `type` from `attrs`, a keyword list (or map) of the
  array's keys.

  `:length` is always required, along with the buffers of the type's
  layout (see the table in the module documentation): `:values` for
  `:bool`, `:fixed_width` and `:fixed_size_list` arrays, `:offsets` and
  `:values` for `:variable_binary` and `:list` arrays, `:children` for
  `:struct` arrays. `:null_count` defaults to `0` and `:validity` to `nil`.
  A `:null` array takes `:length` only.

  Raises `ArgumentError` when `type` is not an `t:Arrow.Type.t/0` map,
  when a required key is missing, or when a key that the layout does not
  have is given. Buffer contents are not validated.

      iex> Arrow.Array.new(Arrow.Type.utf8(), length: 2, offsets: <<0::32, 1::little-32, 2::little-32>>, values: "ab")
      %{
        type: %{name: :utf8},
        length: 2,
        null_count: 0,
        validity: nil,
        offsets: <<0, 0, 0, 0, 1, 0, 0, 0, 2, 0, 0, 0>>,
        values: "ab"
      }
  """
  @spec new(Type.t(), attrs() | map()) :: t()
  def new(type, attrs) when is_list(attrs) or is_map(attrs) do
    attrs = Map.new(attrs)

    case layout_keys(type) do
      :null ->
        null(fetch_length!(type, attrs, []))

      buffer_keys ->
        length = fetch_length!(type, attrs, [:null_count, :validity | buffer_keys])

        base = %{
          type: type,
          length: length,
          null_count: Map.get(attrs, :null_count, 0),
          validity: Map.get(attrs, :validity)
        }

        Enum.reduce(buffer_keys, base, &put_required!(&2, &1, attrs))
    end
  end

  @doc """
  Builds a `:null` array of `length` slots.

      iex> Arrow.Array.null(3)
      %{type: %{name: :null}, length: 3, null_count: 3}
  """
  @spec null(non_neg_integer()) :: null_array()
  def null(length) when is_integer(length) and length >= 0,
    do: %{type: %{name: :null}, length: length, null_count: length}

  def null(length),
    do:
      raise(ArgumentError, "array length must be a non-negative integer, got #{inspect(length)}")

  @doc """
  Builds a dictionary-encoded column: `indices` (an `:int` array) into the
  dictionary registered under `dictionary_id`.
  """
  @spec dictionary(non_neg_integer(), fixed_width_array()) :: dictionary_array()
  def dictionary(dictionary_id, %{type: %{name: :int}} = indices)
      when is_integer(dictionary_id) and dictionary_id >= 0,
      do: %{dictionary_id: dictionary_id, indices: indices}

  def dictionary(dictionary_id, indices) do
    raise ArgumentError,
          "dictionary array requires a non-negative integer id and an :int indices array, " <>
            "got #{inspect(dictionary_id)} and #{inspect(indices)}"
  end

  @doc """
  The number of slots in the array. For a dictionary-encoded column, the
  number of indices.
  """
  @spec length(t()) :: non_neg_integer()
  def length(%{length: n}), do: n
  def length(%{indices: %{length: n}}), do: n

  @doc """
  The number of null slots in the array. For a dictionary-encoded column,
  the number of null indices.
  """
  @spec null_count(t()) :: non_neg_integer()
  def null_count(%{null_count: n}), do: n
  def null_count(%{indices: %{null_count: n}}), do: n

  ## ---------------------------------------------------------------------
  ## Building from values
  ## ---------------------------------------------------------------------

  @doc """
  Builds an array from a list of Elixir values, `nil` being a null slot.

  The first argument is a type (`t:Arrow.Type.t/0`) or, for nested types,
  a field (`t:Arrow.field/0`): the child types of a nested type are not
  part of the type map, they are the `children` of its field, so a nested
  array is described by the same field that goes into the schema.

      iex> Arrow.Array.from_list(Arrow.Type.int32(), [1, nil, 3])
      %{
        type: %{name: :int, bit_width: 32, signed: true},
        length: 3,
        null_count: 1,
        validity: <<0b00000101>>,
        values: <<1, 0, 0, 0, 0, 0, 0, 0, 3, 0, 0, 0>>
      }

      iex> item = Arrow.field("item", Arrow.Type.utf8())
      iex> tags = Arrow.field("tags", Arrow.Type.list(), children: [item])
      iex> array = Arrow.Array.from_list(tags, [["a", "b"], nil, []])
      iex> Arrow.Array.to_list(array)
      [["a", "b"], nil, []]

  `validity` is `nil` when no value is `nil`. The values each type takes
  are the ones `to_list/2` returns, so `to_list(from_list(type, values))
  == values`:

  | type                                   | value                                                    |
  | -------------------------------------- | -------------------------------------------------------- |
  | `:null`                                | `nil`                                                    |
  | `:bool`                                | `true`, `false`                                          |
  | `:int`                                 | an integer in the type's range                           |
  | `:floating_point`                      | a float, `:nan`, `:infinity`, `:neg_infinity`; an integer the width holds exactly is also accepted and stored as a float |
  | `:utf8`, `:large_utf8`                 | a valid UTF-8 binary                                     |
  | `:binary`, `:large_binary`             | a binary                                                 |
  | `:fixed_size_binary`                   | a binary of exactly `byte_width` bytes                   |
  | `:date`, `:time`, `:timestamp`, `:duration` | an integer count of the type's unit (see below for structs) |
  | `:decimal`                             | the unscaled integer, within the type's precision        |
  | `:interval`                            | `:year_month`: integer months; `:day_time`: `%{days:, milliseconds:}`; `:month_day_nano`: `%{months:, days:, nanoseconds:}` |
  | `:list`, `:large_list`                 | a list of child values                                   |
  | `:fixed_size_list`                     | a list of exactly `list_size` child values               |
  | `:struct`                              | a list with one value per member, in field order         |
  | `:map`                                 | a list of `{key, value}` tuples                          |

  A 32-bit float column stores the nearest single-precision value, so only
  values a `float32` holds exactly read back unchanged.

  ## Calendar structs

  Date and time columns also take calendar structs (ISO calendar), which
  are converted exactly or rejected. They are a write-side convenience:
  `to_list/2` always returns the raw integers.

  - `:date` takes a `Date`: days since 1970-01-01 (`:day`), or that
    number times 86 400 000 (`:millisecond`).
  - `:time` takes a `Time`: the time since midnight in the type's unit.
  - `:timestamp` with a timezone takes a `DateTime`. The stored value is
    the instant — time since the UNIX epoch in UTC — whatever zone the
    struct is in; the column's timezone is not consulted and the struct's
    zone is not kept.
  - `:timestamp` without a timezone takes a `NaiveDateTime`: the wall
    clock time since 1970-01-01 00:00:00. A `DateTime` in a naive column
    and a `NaiveDateTime` in a zoned one are rejected rather than guessed
    at.

  A struct with more precision than the unit holds (a `Time` with
  milliseconds in a `:second` column) raises instead of being truncated.

  ## Errors

  Raises `ArgumentError` naming the slot index when a value is of the
  wrong type or out of range, when a value is `nil` in a field with
  `nullable: false`, or when the offsets of a `:utf8`, `:binary` or
  `:list` column would not fit 32 bits (use the `large_` type). An error
  inside a nested value names the child field, and the slot index is then
  the index into that child's values.

  A field with a `dictionary` annotation is rejected: use
  `dictionary_from_list/3`.
  """
  @spec from_list(Type.t() | Arrow.field(), [term()]) :: t()
  def from_list(type_or_field, values) when is_list(values) do
    field = as_field(type_or_field)
    array = build(field, values)

    if not field.nullable and null_count(array) > 0 and field.type.name != :null do
      raise ArgumentError,
            "slot #{Enum.find_index(values, &is_nil/1)}: nil in a field with nullable: false"
    end

    array
  end

  @doc """
  Dictionary-encodes a list of values: returns `{indices, dictionary}`,
  where `dictionary` is an array of the distinct non-nil values in order
  of first appearance (built by `from_list/2` from `type_or_field`) and
  `indices` is an integer array with, for each value, its position in
  `dictionary` — null where the value is `nil`.

  Options:

  - `:index_type` — the integer type of `indices` (default
    `Arrow.Type.int32()`). Raises `ArgumentError` when there are more
    distinct values than it can index.

  Pick a dictionary id, wrap the indices with `dictionary/2` to get the
  column, and keep the dictionary in the registry under that id:

      iex> {indices, dictionary} = Arrow.Array.dictionary_from_list(Arrow.Type.utf8(), ["a", "b", nil, "a"])
      iex> Arrow.Array.to_list(indices)
      [0, 1, nil, 0]
      iex> Arrow.Array.to_list(dictionary)
      ["a", "b"]
      iex> column = Arrow.Array.dictionary(7, indices)
      iex> Arrow.Array.to_list(column, %{7 => dictionary})
      ["a", "b", nil, "a"]
  """
  @spec dictionary_from_list(Type.t() | Arrow.field(), [term()], index_type: Type.int_type()) ::
          {fixed_width_array(), t()}
  def dictionary_from_list(type_or_field, values, opts \\ []) when is_list(values) do
    index_type = Keyword.validate!(opts, index_type: Type.int32())[:index_type]

    if not match?(%{name: :int}, index_type) do
      raise ArgumentError, ":index_type must be an :int type, got #{inspect(index_type)}"
    end

    {indices, distinct} = dictionary_encode(values, %{}, [], [])
    {from_list(index_type, indices), from_list(type_or_field, distinct)}
  end

  defp dictionary_encode([nil | t], seen, indices, distinct),
    do: dictionary_encode(t, seen, [nil | indices], distinct)

  defp dictionary_encode([v | t], seen, indices, distinct) do
    case seen do
      %{^v => i} ->
        dictionary_encode(t, seen, [i | indices], distinct)

      _ ->
        i = map_size(seen)
        dictionary_encode(t, Map.put(seen, v, i), [i | indices], [v | distinct])
    end
  end

  defp dictionary_encode([], _seen, indices, distinct),
    do: {:lists.reverse(indices), :lists.reverse(distinct)}

  defp as_field(%{type: %{name: _}, children: _, nullable: _} = field), do: field

  defp as_field(%{name: name} = type) when is_atom(name),
    do: %{name: "", type: type, nullable: true, children: [], metadata: %{}, dictionary: nil}

  defp as_field(other),
    do: raise(ArgumentError, "expected an Arrow.Type map or a field map, got #{inspect(other)}")

  defp build(%{dictionary: %{}} = field, _values) do
    raise ArgumentError,
          "field #{inspect(field.name)} is dictionary-encoded; build its column " <>
            "with Arrow.Array.dictionary_from_list/3"
  end

  defp build(%{type: %{name: :null}}, values) do
    case Enum.find_index(values, &(&1 != nil)) do
      nil -> null(Kernel.length(values))
      i -> bad_slot!(i, Enum.at(values, i), "is not nil")
    end
  end

  defp build(%{type: %{name: :bool} = type}, values),
    do: leaf(type, values, %{values: Buffer.pack_bools(values)})

  defp build(%{type: %{name: name} = type}, values) when name in [:date, :time, :timestamp] do
    values = if Enum.any?(values, &is_struct/1), do: temporal(values, type, 0, []), else: values
    primitive(type, values)
  end

  defp build(%{type: %{name: :decimal, precision: precision} = type}, values) do
    limit = Integer.pow(10, precision)

    case Enum.find_index(values, &(is_integer(&1) and (&1 >= limit or &1 <= -limit))) do
      nil -> primitive(type, values)
      i -> bad_slot!(i, Enum.at(values, i), "has more than #{precision} digits")
    end
  end

  defp build(%{type: %{name: :interval, unit: :day_time} = type}, values),
    do: leaf(type, values, %{values: pack_day_time(values, 0, <<>>)})

  defp build(%{type: %{name: :interval, unit: :month_day_nano} = type}, values),
    do: leaf(type, values, %{values: pack_month_day_nano(values, 0, <<>>)})

  defp build(%{type: %{name: name} = type}, values)
       when name in [:int, :floating_point, :duration, :interval],
       do: primitive(type, values)

  defp build(%{type: %{name: :fixed_size_binary, byte_width: width} = type}, values),
    do: leaf(type, values, %{values: pack_fixed_binaries(values, width, 0, <<>>)})

  defp build(%{type: %{name: name} = type}, values)
       when name in [:utf8, :binary, :large_utf8, :large_binary] do
    bits = offset_width(type) * 8
    utf8? = name in [:utf8, :large_utf8]
    {offsets, data} = pack_binaries(values, utf8?, bits, 0, 0, <<0::size(bits)>>, <<>>)
    leaf(type, values, %{offsets: offsets, values: data})
  end

  defp build(%{type: %{name: name} = type, children: children}, values)
       when name in [:list, :large_list] do
    child = only_child!(type, children)
    bits = offset_width(type) * 8
    {offsets, items} = pack_lists(values, bits, 0, 0, <<0::size(bits)>>, [])
    leaf(type, values, %{offsets: offsets, values: build_child(child, items, 0)})
  end

  defp build(%{type: %{name: :map} = type, children: children}, values) do
    case only_child!(type, children) do
      %{type: %{name: :struct} = entries_type, children: [key_field, value_field]} ->
        {offsets, keys, items} = pack_maps(values, 0, 0, <<0::32>>, [], [])

        entries = %{
          type: entries_type,
          length: Kernel.length(keys),
          null_count: 0,
          validity: nil,
          children: [
            build_child(%{key_field | nullable: false}, keys, 0),
            build_child(value_field, items, 0)
          ]
        }

        leaf(type, values, %{offsets: offsets, values: entries})

      _ ->
        raise ArgumentError,
              "a :map field needs one :struct child with a key field and a value field"
    end
  end

  defp build(
         %{type: %{name: :fixed_size_list, list_size: size} = type, children: children},
         values
       ) do
    child = only_child!(type, children)
    array = leaf(type, values, %{values: nil})
    items = pack_fixed_lists(values, size, 0, [])
    %{array | values: build_child(child, items, array.null_count * size)}
  end

  defp build(%{type: %{name: :struct} = type, children: fields}, values) do
    array = leaf(type, values, %{children: []})
    members = Kernel.length(fields)
    empty = :lists.duplicate(members, [])
    columns = struct_columns(:lists.reverse(values), members, array.length - 1, empty)

    children =
      fields
      |> Enum.zip(columns)
      |> Enum.map(fn {field, column} -> build_child(field, column, array.null_count) end)

    %{array | children: children}
  end

  defp build(%{type: type}, _values),
    do: raise(ArgumentError, "cannot build an array of type #{inspect(type)}")

  # The array of a type whose slots are nil-or-value, around `buffers`.
  defp leaf(type, values, buffers) do
    {validity, null_count} = Buffer.validity_from_list(values)

    Map.merge(
      %{type: type, length: Kernel.length(values), null_count: null_count, validity: validity},
      buffers
    )
  end

  defp primitive(type, values),
    do: leaf(type, values, %{values: Buffer.pack_primitive(values, Type.primitive_kind(type))})

  defp only_child!(_type, [child]), do: child

  defp only_child!(type, _children) do
    raise ArgumentError,
          "a #{inspect(type.name)} array is described by a field with exactly one child " <>
            "field, e.g. Arrow.field(\"col\", type, children: [Arrow.field(\"item\", item_type)])"
  end

  # Builds the array of a child field. `placeholders` is the number of nils
  # in `values` that stand in for the slots of a null parent, and so do not
  # count against `nullable: false`.
  defp build_child(field, values, placeholders) do
    array =
      try do
        build(field, values)
      rescue
        e in ArgumentError ->
          reraise ArgumentError,
                  [message: "in child field #{inspect(field.name)}: " <> e.message],
                  __STACKTRACE__
      end

    if not field.nullable and null_count(array) > placeholders and field.type.name != :null do
      raise ArgumentError,
            "child field #{inspect(field.name)} has nullable: false but was given nil"
    end

    array
  end

  @spec bad_slot!(non_neg_integer(), term(), String.t()) :: no_return()
  defp bad_slot!(index, value, problem),
    do: raise(ArgumentError, "slot #{index}: #{inspect(value)} #{problem}")

  defp check_offsets!(sum, 32) when sum > 0x7FFFFFFF do
    raise ArgumentError,
          "offsets up to #{sum} do not fit 32 bits; use the large_ variant of the type"
  end

  defp check_offsets!(_sum, _bits), do: :ok

  defp pack_binaries([v | t], utf8?, bits, i, sum, offsets, data) when is_binary(v) do
    if utf8? and not String.valid?(v), do: bad_slot!(i, v, "is not valid UTF-8")
    sum = sum + byte_size(v)
    offsets = <<offsets::binary, sum::little-size(bits)>>
    pack_binaries(t, utf8?, bits, i + 1, sum, offsets, <<data::binary, v::binary>>)
  end

  defp pack_binaries([nil | t], utf8?, bits, i, sum, offsets, data),
    do:
      pack_binaries(t, utf8?, bits, i + 1, sum, <<offsets::binary, sum::little-size(bits)>>, data)

  defp pack_binaries([], _utf8?, bits, _i, sum, offsets, data) do
    check_offsets!(sum, bits)
    {offsets, data}
  end

  defp pack_binaries([v | _], _utf8?, _bits, i, _sum, _offsets, _data),
    do: bad_slot!(i, v, "is not a binary")

  defp pack_fixed_binaries([v | t], width, i, acc) when is_binary(v) and byte_size(v) == width,
    do: pack_fixed_binaries(t, width, i + 1, <<acc::binary, v::binary>>)

  defp pack_fixed_binaries([nil | t], width, i, acc),
    do: pack_fixed_binaries(t, width, i + 1, <<acc::binary, 0::size(width)-unit(8)>>)

  defp pack_fixed_binaries([], _width, _i, acc), do: acc

  defp pack_fixed_binaries([v | _], width, i, _acc),
    do: bad_slot!(i, v, "is not a #{width}-byte binary")

  defguardp is_int32(v) when is_integer(v) and v >= -0x80000000 and v <= 0x7FFFFFFF

  defguardp is_int64(v)
            when is_integer(v) and v >= -0x8000000000000000 and v <= 0x7FFFFFFFFFFFFFFF

  defp pack_day_time([%{days: d, milliseconds: ms} | t], i, acc)
       when is_int32(d) and is_int32(ms),
       do: pack_day_time(t, i + 1, <<acc::binary, d::little-32, ms::little-32>>)

  defp pack_day_time([nil | t], i, acc), do: pack_day_time(t, i + 1, <<acc::binary, 0::64>>)
  defp pack_day_time([], _i, acc), do: acc

  defp pack_day_time([v | _], i, _acc),
    do: bad_slot!(i, v, "is not a %{days: int32, milliseconds: int32} map")

  defp pack_month_day_nano([%{months: m, days: d, nanoseconds: ns} | t], i, acc)
       when is_int32(m) and is_int32(d) and is_int64(ns),
       do:
         pack_month_day_nano(t, i + 1, <<acc::binary, m::little-32, d::little-32, ns::little-64>>)

  defp pack_month_day_nano([nil | t], i, acc),
    do: pack_month_day_nano(t, i + 1, <<acc::binary, 0::128>>)

  defp pack_month_day_nano([], _i, acc), do: acc

  defp pack_month_day_nano([v | _], i, _acc),
    do: bad_slot!(i, v, "is not a %{months: int32, days: int32, nanoseconds: int64} map")

  # Offsets of the list slots, plus all their items in one list.
  defp pack_lists([v | t], bits, i, sum, offsets, items) when is_list(v) do
    sum = sum + proper_length!(v, i)
    pack_lists(t, bits, i + 1, sum, <<offsets::binary, sum::little-size(bits)>>, [v | items])
  end

  defp pack_lists([nil | t], bits, i, sum, offsets, items),
    do: pack_lists(t, bits, i + 1, sum, <<offsets::binary, sum::little-size(bits)>>, items)

  defp pack_lists([], bits, _i, sum, offsets, items) do
    check_offsets!(sum, bits)
    {offsets, :lists.append(:lists.reverse(items))}
  end

  defp pack_lists([v | _], _bits, i, _sum, _offsets, _items), do: bad_slot!(i, v, "is not a list")

  defp proper_length!(list, i) do
    Kernel.length(list)
  rescue
    ArgumentError -> bad_slot!(i, list, "is not a proper list")
  end

  defp pack_maps([v | t], i, sum, offsets, keys, items) when is_list(v) do
    case unzip_pairs(v, keys, items, sum) do
      {keys, items, sum} ->
        pack_maps(t, i + 1, sum, <<offsets::binary, sum::little-32>>, keys, items)

      :error ->
        bad_slot!(i, v, "is not a list of {key, value} tuples")
    end
  end

  defp pack_maps([nil | t], i, sum, offsets, keys, items),
    do: pack_maps(t, i + 1, sum, <<offsets::binary, sum::little-32>>, keys, items)

  defp pack_maps([], _i, sum, offsets, keys, items) do
    check_offsets!(sum, 32)
    {offsets, :lists.reverse(keys), :lists.reverse(items)}
  end

  defp pack_maps([v | _], i, _sum, _offsets, _keys, _items),
    do: bad_slot!(i, v, "is not a list of {key, value} tuples")

  defp unzip_pairs([{k, v} | t], keys, items, n),
    do: unzip_pairs(t, [k | keys], [v | items], n + 1)

  defp unzip_pairs([], keys, items, n), do: {keys, items, n}
  defp unzip_pairs(_other, _keys, _items, _n), do: :error

  # All the items of the fixed-size slots in one list; a null slot
  # contributes `size` nils.
  defp pack_fixed_lists([v | t], size, i, acc) when is_list(v) do
    if proper_length!(v, i) != size, do: bad_slot!(i, v, "is not a list of #{size} items")
    pack_fixed_lists(t, size, i + 1, [v | acc])
  end

  defp pack_fixed_lists([nil | t], size, i, acc),
    do: pack_fixed_lists(t, size, i + 1, [:lists.duplicate(size, nil) | acc])

  defp pack_fixed_lists([], _size, _i, acc), do: :lists.append(:lists.reverse(acc))

  defp pack_fixed_lists([v | _], size, i, _acc),
    do: bad_slot!(i, v, "is not a list of #{size} items")

  # Rows (last first) to one list per member; a null row contributes a nil
  # to every member.
  defp struct_columns([nil | rows], members, i, columns),
    do: struct_columns(rows, members, i - 1, Enum.map(columns, &[nil | &1]))

  defp struct_columns([row | rows], members, i, columns) when is_list(row) do
    if proper_length!(row, i) != members do
      bad_slot!(i, row, "is not a list of #{members} member values")
    end

    struct_columns(rows, members, i - 1, cons_each(row, columns))
  end

  defp struct_columns([], _members, _i, columns), do: columns

  defp struct_columns([row | _], members, i, _columns),
    do: bad_slot!(i, row, "is not a list of #{members} member values")

  defp cons_each([v | row], [column | columns]), do: [[v | column] | cons_each(row, columns)]
  defp cons_each([], []), do: []

  ## ----- Calendar structs -----

  # 1970-01-01 as a gregorian day number.
  @epoch_days 719_528

  defp temporal([v | t], type, i, acc),
    do: temporal(t, type, i + 1, [temporal_value(v, type, i) | acc])

  defp temporal([], _type, _i, acc), do: :lists.reverse(acc)

  defp temporal_value(%Date{calendar: Calendar.ISO} = date, %{name: :date, unit: unit}, _i) do
    days = Date.to_gregorian_days(date) - @epoch_days
    if unit == :day, do: days, else: days * 86_400_000
  end

  defp temporal_value(%Time{calendar: Calendar.ISO} = time, %{name: :time, unit: unit}, i) do
    {seconds, microseconds} = Time.to_seconds_after_midnight(time)
    from_microseconds(seconds * 1_000_000 + microseconds, unit, time, i)
  end

  defp temporal_value(%DateTime{} = datetime, %{name: :timestamp, unit: unit, timezone: tz}, i)
       when is_binary(tz),
       do: from_microseconds(DateTime.to_unix(datetime, :microsecond), unit, datetime, i)

  defp temporal_value(
         %NaiveDateTime{calendar: Calendar.ISO} = naive,
         %{name: :timestamp, unit: unit, timezone: nil},
         i
       ) do
    naive
    |> NaiveDateTime.diff(~N[1970-01-01 00:00:00], :microsecond)
    |> from_microseconds(unit, naive, i)
  end

  defp temporal_value(%_{} = value, type, i),
    do: bad_slot!(i, value, "cannot be stored in a column of type #{inspect(type)}")

  defp temporal_value(value, _type, _i), do: value

  defp from_microseconds(us, :nanosecond, _value, _i), do: us * 1000
  defp from_microseconds(us, :microsecond, _value, _i), do: us
  defp from_microseconds(us, :millisecond, value, i), do: exact_div(us, 1000, value, i)
  defp from_microseconds(us, :second, value, i), do: exact_div(us, 1_000_000, value, i)

  defp exact_div(us, divisor, _value, _i) when rem(us, divisor) == 0, do: div(us, divisor)

  defp exact_div(_us, _divisor, value, i),
    do: bad_slot!(i, value, "has more precision than the column's unit holds")

  ## ---------------------------------------------------------------------
  ## Reading values
  ## ---------------------------------------------------------------------

  @doc """
  Converts an array into a list of Elixir values, with `nil` for null
  slots. Pass the `dictionaries` registry to resolve dictionary-encoded
  columns to their dictionary values.

  The value of a slot, by type:

  - `:bool` — `true | false`.
  - `:int`, `:date`, `:time`, `:timestamp`, `:duration`, `:interval` with
    unit `:year_month` — the raw integer, in the type's unit.
  - `:floating_point` — a float, or `:nan`, `:infinity`, `:neg_infinity`
    for the values a BEAM float cannot hold.
  - `:decimal` — the *unscaled* integer.
  - `:utf8`, `:binary`, `:large_utf8`, `:large_binary`,
    `:fixed_size_binary` — a binary.
  - `:interval` — `%{days:, milliseconds:}` for `:day_time`,
    `%{months:, days:, nanoseconds:}` for `:month_day_nano`.
  - `:list`, `:large_list`, `:fixed_size_list` — a list of child values.
  - `:struct` — a list with one value per member, in field order (the
    member names are in the schema, not in the array).
  - `:map` — a list of `{key, value}` tuples.

  The work is linear in the size of the column. Binaries of more than 64
  bytes are sub-binaries of the array's buffers.

  The length of most arrays is bounded by the size of their buffers. A
  `:null` array (like a struct array without members) has none: its length
  is only a number, which data decoded from an untrusted source may set to
  anything. Converting such an array of more than #{@max_unbacked} slots
  raises `ArgumentError` rather than build a list out of nothing; walk it
  with `reduce/4` or `stream/2`, which work in constant memory, and bound
  what the decoders accept with their `:max_rows` option.

      iex> Arrow.Array.to_list(Arrow.Array.from_list(Arrow.Type.float64(), [1.5, nil, :nan]))
      [1.5, nil, :nan]
  """
  @spec to_list(t(), dictionaries()) :: [term()]
  def to_list(array, dictionaries \\ %{})

  def to_list(%{dictionary_id: id, indices: indices}, dicts) do
    dictionary = dictionary_tuple!(dicts, id)
    size = tuple_size(dictionary)
    indices |> to_list(dicts) |> Enum.map(&lookup(&1, dictionary, size, id))
  end

  def to_list(%{length: 0}, _dicts), do: []

  def to_list(%{type: %{name: :null}, length: n}, _dicts),
    do: :lists.duplicate(unbacked!(n), nil)

  def to_list(%{type: %{name: :bool}} = a, _dicts),
    do: Buffer.unpack_bools(a.values, a.validity, a.length)

  def to_list(%{type: %{name: :interval, unit: :day_time}} = a, _dicts),
    do: a.values |> day_times(a.length, []) |> finish(a)

  def to_list(%{type: %{name: :interval, unit: :month_day_nano}} = a, _dicts),
    do: a.values |> month_day_nanos(a.length, []) |> finish(a)

  def to_list(%{type: %{name: name} = type} = a, _dicts) when name in @primitive_names,
    do: Buffer.unpack_primitive(a.values, Type.primitive_kind(type), a.length, a.validity)

  def to_list(%{type: %{name: :fixed_size_binary, byte_width: width}} = a, _dicts),
    do: a.values |> fixed_binaries(width, a.length, []) |> finish(a)

  def to_list(%{type: %{name: name}} = a, _dicts) when name in [:utf8, :binary],
    do: Buffer.slice_variable(a.offsets, a.values, a.length, a.validity)

  def to_list(%{type: %{name: name}} = a, _dicts) when name in [:large_utf8, :large_binary],
    do: Buffer.slice_variable_large(a.offsets, a.values, a.length, a.validity)

  def to_list(%{type: %{name: name}} = a, dicts) when name in [:list, :large_list] do
    {first, offsets, count} = offsets(a)
    items = a.values |> slice(first, count) |> to_list(dicts)
    offsets |> group(first, items, []) |> finish(a)
  end

  def to_list(%{type: %{name: :map}} = a, dicts) do
    {first, offsets, count} = offsets(a)
    %{type: %{name: :struct}, children: [keys, items]} = slice(a.values, first, count)
    pairs = :lists.zip(to_list(keys, dicts), to_list(items, dicts))
    offsets |> group(first, pairs, []) |> finish(a)
  end

  def to_list(%{type: %{name: :fixed_size_list, list_size: 0}} = a, _dicts),
    do: a.length |> unbacked!() |> :lists.duplicate([]) |> finish(a)

  def to_list(%{type: %{name: :fixed_size_list, list_size: size}} = a, dicts) do
    items = a.values |> slice(0, a.length * size) |> to_list(dicts)
    items |> chunks(size, a.length, []) |> finish(a)
  end

  def to_list(%{type: %{name: :struct}, children: [], length: n} = a, _dicts),
    do: n |> unbacked!() |> :lists.duplicate([]) |> finish(a)

  def to_list(%{type: %{name: :struct}, children: children, length: n} = a, dicts) do
    columns = Enum.map(children, &(&1 |> slice(0, n) |> to_list(dicts)))
    columns |> rows(n, []) |> finish(a)
  end

  @doc """
  The value of slot `index` (zero-based): what `to_list/2` has at that
  position, without converting the rest of the column. `nil` for a null
  slot.

  Constant time for every type whose slot is a single value; for a nested
  type, proportional to the size of that one slot. A dictionary-encoded
  column needs the `dictionaries` registry and looks the one entry up in
  it.

  Raises `ArgumentError` when `index` is not in `0..length - 1`.

      iex> array = Arrow.Array.from_list(Arrow.Type.utf8(), ["a", nil, "c"])
      iex> {Arrow.Array.at(array, 2), Arrow.Array.at(array, 1)}
      {"c", nil}
  """
  @spec at(t(), non_neg_integer(), dictionaries()) :: term()
  def at(array, index, dictionaries \\ %{})

  def at(%{dictionary_id: id, indices: indices}, index, dicts) do
    case {at(indices, index), dicts} do
      {nil, _} ->
        nil

      {i, %{^id => %{} = dictionary}} ->
        size = len(dictionary)
        if i < 0 or i >= size, do: lookup(i, {}, size, id), else: at(dictionary, i, dicts)

      _ ->
        raise ArgumentError, "no dictionary registered for id #{id}"
    end
  end

  def at(%{type: %{name: :null}, length: n}, index, _dicts)
      when is_integer(index) and index >= 0 and index < n,
      do: nil

  def at(%{validity: validity, length: n} = a, index, dicts)
      when is_integer(index) and index >= 0 and index < n do
    if Buffer.valid?(validity, index), do: value_at(a, index, dicts), else: nil
  end

  def at(array, index, _dicts) do
    raise ArgumentError,
          "index #{inspect(index)} is out of range for an array of length #{len(array)}"
  end

  defp value_at(%{type: %{name: :bool}, values: values}, i, _dicts),
    do: Buffer.bit_at(values, i) == 1

  defp value_at(%{type: %{name: :fixed_size_binary, byte_width: w}, values: values}, i, _dicts),
    do: binary_part(values, i * w, w)

  defp value_at(%{type: %{name: :interval, unit: unit}} = a, i, dicts) when unit != :year_month,
    do: a |> slice(i, 1) |> to_list(dicts) |> hd()

  defp value_at(%{type: %{name: name} = type, values: values}, i, _dicts)
       when name in @primitive_names,
       do: Buffer.primitive_at(values, Type.primitive_kind(type), i)

  defp value_at(%{type: %{name: name} = type, offsets: offsets, values: values}, i, _dicts)
       when name in [:utf8, :binary, :large_utf8, :large_binary] do
    kind = offset_kind(type)
    from = Buffer.primitive_at(offsets, kind, i)
    binary_part(values, from, Buffer.primitive_at(offsets, kind, i + 1) - from)
  end

  # Nested types: the one-slot slice shares every buffer with the array.
  defp value_at(a, i, dicts), do: a |> slice(i, 1) |> to_list(dicts) |> hd()

  @doc """
  The `length` slots starting at `offset`, as an array of its own.

  Array maps have no offset field, so a slice is an ordinary array whose
  buffers start at slot 0:

  - Values and offsets buffers are zero-copy sub-binaries of the source.
    The slice of a `:utf8`, `:binary`, `:list` or `:map` array keeps the
    whole values buffer (or child array) and takes `length + 1` offsets,
    which then do not start at zero — the Arrow format allows that, and
    every function here and the IPC encoders handle it. `copy/1` compacts
    such an array.
  - A bitmap (validity, `:bool` values) is a zero-copy sub-binary when
    `offset` is a multiple of 8, and otherwise re-packed — bitmaps are the
    only buffers that are ever copied, at one bit per slot.
  - `null_count` is recounted for the slice, and `validity` is `nil` when
    the slice has no nulls.
  - The children of `:struct` and `:fixed_size_list` arrays, and the
    indices of a dictionary-encoded column, are sliced the same way.

  A slice keeps the source's buffers alive, like any sub-binary; use
  `copy/1` to detach it. Raises `ArgumentError` unless
  `0 <= offset` and `offset + length <= Arrow.Array.length(array)`.

      iex> array = Arrow.Array.from_list(Arrow.Type.int32(), [1, nil, 3, 4])
      iex> array |> Arrow.Array.slice(1, 2) |> Arrow.Array.to_list()
      [nil, 3]
  """
  @spec slice(t(), non_neg_integer(), non_neg_integer()) :: t()
  def slice(%{dictionary_id: _, indices: indices} = array, offset, length),
    do: %{array | indices: slice(indices, offset, length)}

  def slice(%{length: n} = array, 0, n), do: array

  def slice(%{length: n} = array, offset, length)
      when is_integer(offset) and is_integer(length) and offset >= 0 and length >= 0 and
             offset + length <= n,
      do: do_slice(array, offset, length)

  def slice(array, offset, length) do
    raise ArgumentError,
          "slice at #{inspect(offset)} of #{inspect(length)} slots is out of range " <>
            "for an array of length #{len(array)}"
  end

  defp do_slice(%{type: %{name: :null}}, _offset, count), do: null(count)

  defp do_slice(%{type: type} = a, offset, count) do
    {validity, null_count} = slice_validity(a, offset, count)
    a = %{a | length: count, null_count: null_count, validity: validity}

    case Type.layout(type) do
      :bool ->
        %{a | values: Buffer.slice_bitmap(a.values, offset, count)}

      :fixed_width ->
        width = Type.byte_width(type)
        %{a | values: binary_part(a.values, offset * width, count * width)}

      layout when layout in [:variable_binary, :list] ->
        width = offset_width(type)
        %{a | offsets: binary_part(a.offsets, offset * width, (count + 1) * width)}

      :fixed_size_list ->
        %{a | values: slice(a.values, offset * type.list_size, count * type.list_size)}

      :struct ->
        %{a | children: Enum.map(a.children, &slice(&1, offset, count))}
    end
  end

  defp slice_validity(%{validity: nil}, _offset, _count), do: {nil, 0}
  defp slice_validity(%{null_count: 0}, _offset, _count), do: {nil, 0}

  defp slice_validity(%{validity: validity}, offset, count) do
    bitmap = Buffer.slice_bitmap(validity, offset, count)

    case count - Buffer.count_set_bits(bitmap, count) do
      0 -> {nil, 0}
      null_count -> {bitmap, null_count}
    end
  end

  @doc false
  # The first `n` slots of the array for every `n` of `lengths`, which
  # must be in ascending order, made in one pass.
  #
  # Each is `slice(array, 0, n)`, with one difference: what the offsets
  # of a prefix refer to is cut off at the last of them — the values
  # buffer of a `:utf8` or `:binary` prefix, and the child of a `:list`
  # or `:map` prefix, which is a prefix too — where a slice keeps all of
  # it. A prefix therefore holds nothing of the slots after it (beyond
  # the bits that share a byte with its own): an encoder writes its
  # values and no others, and a child that is a dictionary column has no
  # indices of later slots, which may refer to entries its dictionary did
  # not have yet when the prefix was the whole array. An offset that does
  # not lie within the values or the child (possible between the first
  # and the last where only the `:basic` level of `Arrow.validate/2` has
  # passed) cuts nothing off.
  #
  # `slice/3` counts the nulls of its range, so slicing a long array many
  # times costs the bitmap times the number of slices. Here every bit is
  # counted once: the work is linear in the size of the array plus the
  # number of prefixes times the number of arrays in its tree.
  #
  # The incremental stream decoder hands out the versions of a dictionary
  # that deltas extend as prefixes of one array.
  @spec prefixes(t(), [non_neg_integer()]) :: [t()]
  def prefixes(%{dictionary_id: _, indices: indices} = array, lengths),
    do: indices |> prefixes(lengths) |> Enum.map(&%{array | indices: &1})

  def prefixes(%{type: %{name: :null}, length: total} = array, lengths) do
    Enum.map(lengths, fn
      ^total -> array
      n when n < total -> null(n)
      n -> slice(array, 0, n)
    end)
  end

  def prefixes(%{type: type, length: total} = a, lengths) do
    buffers =
      case Type.layout(type) do
        :bool ->
          Enum.map(lengths, &%{values: Buffer.slice_bitmap(a.values, 0, &1)})

        :fixed_width ->
          width = Type.byte_width(type)
          Enum.map(lengths, &%{values: binary_part(a.values, 0, &1 * width)})

        :variable_binary ->
          width = offset_width(type)

          Enum.zip_with(lengths, prefix_ends(a, lengths, byte_size(a.values)), fn n, last ->
            %{
              offsets: binary_part(a.offsets, 0, (n + 1) * width),
              values: binary_part(a.values, 0, last)
            }
          end)

        :list ->
          width = offset_width(type)
          children = prefixes(a.values, prefix_ends(a, lengths, len(a.values)))

          Enum.zip_with(lengths, children, fn n, child ->
            %{offsets: binary_part(a.offsets, 0, (n + 1) * width), values: child}
          end)

        :fixed_size_list ->
          a.values
          |> prefixes(Enum.map(lengths, &(&1 * type.list_size)))
          |> Enum.map(&%{values: &1})

        :struct ->
          a.children
          |> Enum.map(&prefixes(&1, lengths))
          |> Enum.reduce(Enum.map(lengths, fn _ -> [] end), fn member, rows ->
            Enum.zip_with(member, rows, &[&1 | &2])
          end)
          |> Enum.map(&%{children: :lists.reverse(&1)})
      end

    [lengths, prefix_validities(a, lengths), buffers]
    |> Enum.zip_with(fn
      [^total, _validity, _buffers] ->
        a

      [n, {validity, null_count}, buffers] ->
        Map.merge(%{a | length: n, null_count: null_count, validity: validity}, buffers)
    end)
  end

  # The offset at each length, or `limit` where it is not within it.
  defp prefix_ends(%{type: type, offsets: offsets}, lengths, limit) do
    kind = offset_kind(type)

    Enum.map(lengths, fn n ->
      case Buffer.primitive_at(offsets, kind, n) do
        last when last >= 0 and last <= limit -> last
        _ -> limit
      end
    end)
  end

  # What slice_validity/3 returns for each prefix.
  defp prefix_validities(%{validity: validity, null_count: nulls}, lengths)
       when validity == nil or nulls == 0,
       do: Enum.map(lengths, fn _ -> {nil, 0} end)

  defp prefix_validities(%{validity: validity}, lengths) do
    {validities, _counted} =
      Enum.map_reduce(lengths, {0, 0}, fn n, {from, set} ->
        # Lengths that do not ascend (offsets that do not, in a child)
        # are counted from the start.
        {from, set} = if n < from, do: {0, 0}, else: {from, set}
        added = Buffer.slice_bitmap(validity, from, n - from)
        set = set + Buffer.count_set_bits(added, n - from)
        prefix = if set == n, do: {nil, 0}, else: {Buffer.slice_bitmap(validity, 0, n), n - set}
        {prefix, {n, set}}
      end)

    validities
  end

  @doc """
  Folds `fun` over the values of the array, in slot order, without
  building the list of all of them: `fun.(value, acc)` returns the new
  accumulator, as with `Enum.reduce/3`. The values are those of
  `to_list/2`.

  The column is converted #{@chunk} slots at a time, so memory use is
  that of one chunk whatever the length of the column. The dictionaries of
  dictionary-encoded columns are converted once, up front.

      iex> array = Arrow.Array.from_list(Arrow.Type.int64(), [1, nil, 3])
      iex> Arrow.Array.reduce(array, 0, fn value, sum -> sum + (value || 0) end)
      4
  """
  @spec reduce(t(), acc, (term(), acc -> acc), dictionaries()) :: acc when acc: term()
  def reduce(array, acc, fun, dictionaries \\ %{}) when is_function(fun, 2),
    do: reduce_chunks(array, len(array), 0, resolve_dictionaries(array, dictionaries), acc, fun)

  defp reduce_chunks(_array, n, n, _dicts, acc, _fun), do: acc

  defp reduce_chunks(array, n, offset, dicts, acc, fun) do
    count = min(@chunk, n - offset)
    acc = :lists.foldl(fun, acc, array |> slice(offset, count) |> to_list(dicts))
    reduce_chunks(array, n, offset + count, dicts, acc, fun)
  end

  @doc """
  A lazy `Stream` of the values of the array, in slot order — the values
  of `to_list/2`, produced #{@chunk} slots at a time as the stream is
  consumed.

      iex> array = Arrow.Array.from_list(Arrow.Type.int64(), [5, 6, 7, 8])
      iex> array |> Arrow.Array.stream() |> Stream.filter(&(&1 > 5)) |> Enum.take(2)
      [6, 7]
  """
  @spec stream(t(), dictionaries()) :: Enumerable.t()
  def stream(array, dictionaries \\ %{}) do
    n = len(array)

    Stream.resource(
      fn -> {0, resolve_dictionaries(array, dictionaries)} end,
      fn
        {^n, _dicts} = state ->
          {:halt, state}

        {offset, dicts} ->
          count = min(@chunk, n - offset)
          {array |> slice(offset, count) |> to_list(dicts), {offset + count, dicts}}
      end,
      fn _state -> :ok end
    )
  end

  @doc """
  Returns the array with every buffer copied into a binary of its own,
  recursively through child arrays.

  The buffers of a decoded array are sub-binaries of the IPC data it was
  decoded from, and those of a slice are sub-binaries of its source: one
  small column keeps the whole message alive. A copy references nothing
  else, so the original can be garbage collected.

  The copy is also compacted: buffers are trimmed to the array's length,
  and the offsets of a sliced `:utf8`, `:binary`, `:list` or `:map` array
  are rebased to zero so that only the bytes (or child slots) the array
  refers to are kept.

  For a dictionary-encoded column the indices are copied; the dictionary
  is a separate array in the registry.

      iex> array = Arrow.Array.from_list(Arrow.Type.utf8(), ["a", "bb", "ccc"])
      iex> Arrow.Array.copy(Arrow.Array.slice(array, 1, 2))
      %{
        type: %{name: :utf8},
        length: 2,
        null_count: 0,
        validity: nil,
        offsets: <<0, 0, 0, 0, 2, 0, 0, 0, 5, 0, 0, 0>>,
        values: "bbccc"
      }
  """
  @spec copy(t()) :: t()
  def copy(%{dictionary_id: _, indices: indices} = array), do: %{array | indices: copy(indices)}
  def copy(%{type: %{name: :null}} = array), do: array

  def copy(%{type: type, length: n} = a) do
    a = %{a | validity: a.validity && detach(a.validity, 0, (n + 7) >>> 3)}

    case Type.layout(type) do
      :bool ->
        %{a | values: detach(a.values, 0, (n + 7) >>> 3)}

      :fixed_width ->
        %{a | values: detach(a.values, 0, n * Type.byte_width(type))}

      :variable_binary ->
        {offsets, first, count} = rebased_offsets(a)
        %{a | offsets: offsets, values: detach(a.values, first, count)}

      :list ->
        {offsets, first, count} = rebased_offsets(a)
        %{a | offsets: offsets, values: a.values |> slice(first, count) |> copy()}

      :fixed_size_list ->
        %{a | values: a.values |> slice(0, n * type.list_size) |> copy()}

      :struct ->
        %{a | children: Enum.map(a.children, &(&1 |> slice(0, n) |> copy()))}
    end
  end

  @doc """
  Concatenates a non-empty list of arrays of one type into a single
  array: the slots of the first, then those of the second, and so on.

      iex> a = Arrow.Array.from_list(Arrow.Type.utf8(), ["a", nil])
      iex> b = Arrow.Array.from_list(Arrow.Type.utf8(), ["bc"])
      iex> Arrow.Array.concat([a, b])
      %{
        type: %{name: :utf8},
        length: 3,
        null_count: 1,
        validity: <<0b101>>,
        offsets: <<0, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 3, 0, 0, 0>>,
        values: "abc"
      }

  Every layout is supported, nested ones recursively. Dictionary-encoded
  columns are concatenated when they use the same dictionary id: the
  result is the concatenation of their indices, to be read with the same
  dictionary.

  The work and the memory are linear in the size of the result: each
  buffer of the result is assembled as iodata out of the inputs' buffers
  and flattened once. Inputs may be slices (offsets that do not start at
  zero, shared values buffers); the result is compact, its offsets start
  at zero and it references none of the inputs' buffers. `validity` is
  `nil` when no input has nulls. A list of one array is returned as it
  is, as is the one array that has slots when the others of a
  non-nested type are empty.

  Raises `ArgumentError` when the list is empty, when the arrays are not
  all of the same type (for nested arrays: all the way down), when
  dictionary-encoded columns use different dictionary ids, and when the
  32-bit offsets of the result would overflow (`:utf8`, `:binary`,
  `:list`, `:map`; use the `large_` types). The inputs are expected to
  pass `Arrow.validate/2`, and the result then does, at the `:full`
  level too.
  """
  @spec concat([t(), ...]) :: t()
  def concat([%{} = array]), do: array

  def concat([%{dictionary_id: id, indices: _} = first | _] = arrays) do
    indices =
      Enum.map(arrays, fn
        %{dictionary_id: ^id, indices: indices} -> indices
        other -> concat_mismatch!(first, other)
      end)

    %{dictionary_id: id, indices: concat(indices)}
  end

  def concat([%{type: type} = first | rest] = arrays) do
    Enum.each(rest, fn
      %{type: ^type} -> :ok
      other -> concat_mismatch!(first, other)
    end)

    layout = Type.layout(type)

    # The children of an empty nested array still have a type to check;
    # an empty array without children has nothing to contribute.
    case nested_layout?(layout) || Enum.reject(arrays, &(&1.length == 0)) do
      true -> concat_layout(layout, type, arrays)
      [] -> first
      [array] -> array
      arrays -> concat_layout(layout, type, arrays)
    end
  end

  def concat(other) do
    raise ArgumentError,
          "concat/1 takes a non-empty list of arrays, got #{inspect(other, limit: 5)}"
  end

  defp nested_layout?(layout), do: layout in [:list, :fixed_size_list, :struct]

  defp concat_layout(:null, _type, arrays), do: null(sum_of(arrays, :length))

  defp concat_layout(layout, type, arrays) do
    null_count = sum_of(arrays, :null_count)

    array = %{
      type: type,
      length: sum_of(arrays, :length),
      null_count: null_count,
      validity: concat_validity(arrays, null_count)
    }

    case layout do
      :bool ->
        Map.put(array, :values, concat_bits(Enum.map(arrays, &{&1.values, &1.length})))

      :fixed_width ->
        width = Type.byte_width(type)
        values = Enum.map(arrays, &binary_part(&1.values, 0, &1.length * width))
        Map.put(array, :values, IO.iodata_to_binary(values))

      :variable_binary ->
        {offsets, ranges} = concat_offsets(type, arrays)

        values =
          Enum.zip_with(arrays, ranges, fn a, {first, count} ->
            binary_part(a.values, first, count)
          end)

        Map.merge(array, %{offsets: offsets, values: IO.iodata_to_binary(values)})

      :list ->
        {offsets, ranges} = concat_offsets(type, arrays)

        children =
          Enum.zip_with(arrays, ranges, fn a, {first, count} -> slice(a.values, first, count) end)

        Map.merge(array, %{offsets: offsets, values: concat(children)})

      :fixed_size_list ->
        children = Enum.map(arrays, &slice(&1.values, 0, &1.length * type.list_size))
        Map.put(array, :values, concat(children))

      :struct ->
        Map.put(array, :children, concat_members(arrays))
    end
  end

  # The members of struct arrays, concatenated member by member.
  defp concat_members([%{children: first} | _] = arrays) do
    members = Kernel.length(first)

    arrays
    |> Enum.map(fn
      %{children: children, length: n} when Kernel.length(children) == members ->
        Enum.map(children, &slice(&1, 0, n))

      %{children: children} ->
        raise ArgumentError,
              "cannot concatenate :struct arrays with #{members} and " <>
                "#{Kernel.length(children)} members"
    end)
    |> Enum.zip_with(& &1)
    |> Enum.map(&concat/1)
  end

  defp sum_of(arrays, key), do: Enum.reduce(arrays, 0, &(Map.fetch!(&1, key) + &2))

  @spec concat_mismatch!(term(), term()) :: no_return()
  defp concat_mismatch!(a, b) do
    raise ArgumentError,
          "cannot concatenate arrays of different types: #{concat_label(a)} and " <>
            concat_label(b)
  end

  defp concat_label(%{dictionary_id: id}), do: "a column of dictionary #{inspect(id)}"
  defp concat_label(%{type: type}), do: inspect(type)
  defp concat_label(other), do: inspect(other, limit: 5)

  defp concat_validity(_arrays, 0), do: nil

  defp concat_validity(arrays, _null_count) do
    concat_bits(
      Enum.map(arrays, fn
        %{null_count: 0, length: n} -> {nil, n}
        %{validity: validity, length: n} -> {validity, n}
      end)
    )
  end

  # Joins LSB-first bitmaps, given as `{bitmap, bits}` with `nil` for a
  # bitmap of ones. The output is built as iodata: whole bytes are taken
  # from an input as they are while the output is at a byte boundary;
  # otherwise the input is shifted into place as one little-endian
  # integer (see `Arrow.Buffer.slice_bitmap/3`). `carry` holds the
  # `carry_bits` (0..7) bits that do not fill a byte yet.
  defp concat_bits(bitmaps) do
    case Enum.reduce(bitmaps, {[], 0, 0}, &append_bits/2) do
      {acc, _carry, 0} -> IO.iodata_to_binary(acc)
      {acc, carry, _carry_bits} -> IO.iodata_to_binary([acc, carry])
    end
  end

  defp append_bits({_bitmap, 0}, acc), do: acc

  defp append_bits({bitmap, n}, {acc, _carry, 0}) do
    bytes = n >>> 3

    whole =
      if bitmap, do: binary_part(bitmap, 0, bytes), else: :binary.copy(<<0xFF>>, bytes)

    case n &&& 7 do
      0 ->
        {[acc, whole], 0, 0}

      bits ->
        last = if bitmap, do: :binary.at(bitmap, bytes), else: 0xFF
        {[acc, whole], last &&& (1 <<< bits) - 1, bits}
    end
  end

  defp append_bits({bitmap, n}, {acc, carry, carry_bits}) do
    ones = (1 <<< n) - 1

    bits =
      case bitmap do
        nil ->
          ones

        _ ->
          in_bytes = (n + 7) >>> 3
          <<bits::little-size(^in_bytes)-unit(8)>> = binary_part(bitmap, 0, in_bytes)
          bits &&& ones
      end

    bits = carry ||| bits <<< carry_bits
    out_bytes = (n + carry_bits) >>> 3

    {[acc, <<bits::little-size(out_bytes)-unit(8)>>], bits >>> (out_bytes * 8),
     n + carry_bits &&& 7}
  end

  # The offsets buffer of the concatenation, starting at zero, and for
  # each input the `{first, count}` range of its values buffer (or child
  # array) that its offsets span.
  defp concat_offsets(type, arrays) do
    kind = offset_kind(type)
    width = offset_width(type)
    bits = width * 8

    {offsets, ranges, total} =
      Enum.reduce(arrays, {[<<0::size(bits)>>], [], 0}, fn
        %{length: 0}, {offsets, ranges, base} ->
          {offsets, [{0, 0} | ranges], base}

        %{length: n, offsets: own}, {offsets, ranges, base} ->
          first = Buffer.primitive_at(own, kind, 0)
          count = Buffer.primitive_at(own, kind, n) - first
          ends = shift_offsets(binary_part(own, width, n * width), base - first, bits)
          {[offsets, ends], [{first, count} | ranges], base + count}
      end)

    check_offsets!(total, bits)
    {IO.iodata_to_binary(offsets), :lists.reverse(ranges)}
  end

  defp shift_offsets(offsets, 0, _bits), do: offsets

  defp shift_offsets(offsets, delta, bits) do
    for <<offset::little-signed-size(^bits) <- offsets>>, into: <<>> do
      <<offset + delta::little-size(bits)>>
    end
  end

  # A buffer shorter than the array needs is copied as it is: copying is
  # not the place to reject it.
  defp detach(binary, from, size) do
    from = min(from, byte_size(binary))
    :binary.copy(binary_part(binary, from, min(size, byte_size(binary) - from)))
  end

  # The offsets buffer starting at zero, with the range of the values
  # buffer (or child array) it referred to.
  defp rebased_offsets(%{type: type, length: 0}),
    do: {<<0::size(offset_width(type))-unit(8)>>, 0, 0}

  defp rebased_offsets(%{type: type, length: n, offsets: offsets} = a) do
    kind = offset_kind(type)

    case offsets(a) do
      {0, _rest, count} ->
        {detach(offsets, 0, (n + 1) * offset_width(type)), 0, count}

      {first, rest, count} ->
        {Buffer.pack_primitive([0 | Enum.map(rest, &(&1 - first))], kind), first, count}
    end
  end

  ## ----- Reading helpers -----

  defp unbacked!(n) when n <= @max_unbacked, do: n

  defp unbacked!(n) do
    raise ArgumentError,
          "refusing to build a list of #{n} slots that no buffer stands behind " <>
            "(a :null array or a struct without members; the limit is #{@max_unbacked}); " <>
            "use reduce/4 or stream/2"
  end

  defp len(%{length: n}), do: n
  defp len(%{indices: %{length: n}}), do: n

  defp offset_kind(%{name: name}) when name in [:large_utf8, :large_binary, :large_list],
    do: :int64

  defp offset_kind(_type), do: :int32

  defp offset_width(type), do: if(offset_kind(type) == :int64, do: 8, else: 4)

  defp finish(reversed, %{validity: validity, length: n}),
    do: Buffer.reverse_with_validity(reversed, validity, n)

  # {first offset, the `length` offsets after it, number of child slots spanned}
  defp offsets(%{type: type, offsets: offsets, length: n}) do
    [first | rest] = Buffer.unpack_primitive(offsets, offset_kind(type), n + 1)
    {first, rest, :lists.last(rest) - first}
  end

  # Splits `items` at each offset; the groups come out last slot first.
  defp group([to | offsets], from, items, acc) do
    {slot, items} = :lists.split(to - from, items)
    group(offsets, to, items, [slot | acc])
  end

  defp group([], _from, _items, acc), do: acc

  defp chunks(_items, _size, 0, acc), do: acc

  defp chunks(items, size, n, acc) do
    {slot, items} = :lists.split(size, items)
    chunks(items, size, n - 1, [slot | acc])
  end

  defp rows(_columns, 0, acc), do: acc

  defp rows(columns, n, acc),
    do: rows(Enum.map(columns, &tl/1), n - 1, [Enum.map(columns, &hd/1) | acc])

  defp fixed_binaries(_values, _width, 0, acc), do: acc

  defp fixed_binaries(values, width, n, acc) do
    case values do
      <<slot::binary-size(^width), rest::binary>> ->
        fixed_binaries(rest, width, n - 1, [slot | acc])

      _ ->
        short!()
    end
  end

  defp day_times(_values, 0, acc), do: acc

  defp day_times(<<d::little-signed-32, ms::little-signed-32, rest::binary>>, n, acc),
    do: day_times(rest, n - 1, [%{days: d, milliseconds: ms} | acc])

  defp day_times(_values, _n, _acc), do: short!()

  defp month_day_nanos(_values, 0, acc), do: acc

  defp month_day_nanos(
         <<m::little-signed-32, d::little-signed-32, ns::little-signed-64, rest::binary>>,
         n,
         acc
       ),
       do: month_day_nanos(rest, n - 1, [%{months: m, days: d, nanoseconds: ns} | acc])

  defp month_day_nanos(_values, _n, _acc), do: short!()

  @spec short!() :: no_return()
  defp short!(), do: raise(ArgumentError, "values buffer is too short for the array length")

  defp lookup(nil, _dictionary, _size, _id), do: nil

  defp lookup(i, dictionary, size, _id) when i >= 0 and i < size,
    do: :erlang.element(i + 1, dictionary)

  defp lookup(i, _dictionary, size, id) do
    raise ArgumentError,
          "dictionary index #{i} out of bounds for dictionary id #{id} of length #{size}"
  end

  # A registry entry is the dictionary's array, or — inside reduce/4 and
  # stream/2, which convert each dictionary once — the tuple of its values.
  defp dictionary_tuple!(dicts, id) do
    case dicts do
      %{^id => values} when is_tuple(values) -> values
      %{^id => %{} = array} -> array |> to_list(dicts) |> List.to_tuple()
      _ -> raise ArgumentError, "no dictionary registered for id #{id}"
    end
  end

  defp resolve_dictionaries(array, dicts) do
    array
    |> dictionary_ids([])
    |> Enum.reduce(dicts, fn id, acc ->
      case acc do
        %{^id => %{}} -> Map.put(acc, id, dictionary_tuple!(acc, id))
        _ -> acc
      end
    end)
  end

  defp dictionary_ids(%{dictionary_id: id}, acc), do: [id | acc]
  defp dictionary_ids(%{values: %{} = child}, acc), do: dictionary_ids(child, acc)

  defp dictionary_ids(%{children: children}, acc),
    do: Enum.reduce(children, acc, &dictionary_ids/2)

  defp dictionary_ids(_array, acc), do: acc

  # The buffer keys of the type's layout, or :null for the layout without buffers.
  defp layout_keys(%{name: name} = type) when is_atom(name) do
    case Type.layout(type) do
      :null -> :null
      layout when layout in [:bool, :fixed_width, :fixed_size_list] -> [:values]
      layout when layout in [:variable_binary, :list] -> [:offsets, :values]
      :struct -> [:children]
    end
  rescue
    FunctionClauseError -> not_a_type!(type)
  end

  defp layout_keys(type), do: not_a_type!(type)

  @spec not_a_type!(term()) :: no_return()
  defp not_a_type!(type),
    do: raise(ArgumentError, "expected an Arrow.Type map, got #{inspect(type)}")

  defp put_required!(array, key, attrs) do
    case attrs do
      %{^key => value} -> Map.put(array, key, value)
      _ -> raise ArgumentError, "#{inspect(array.type)} array requires #{inspect(key)}"
    end
  end

  defp fetch_length!(type, attrs, other_keys) do
    case Map.keys(attrs) -- [:length | other_keys] do
      [] -> :ok
      extra -> raise ArgumentError, "#{inspect(type)} array has no keys #{inspect(extra)}"
    end

    case attrs do
      %{length: length} when is_integer(length) and length >= 0 ->
        length

      %{length: length} ->
        raise ArgumentError,
              "array length must be a non-negative integer, got #{inspect(length)}"

      _ ->
        raise ArgumentError, "#{inspect(type)} array requires :length"
    end
  end
end
