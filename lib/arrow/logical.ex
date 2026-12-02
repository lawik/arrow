# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.Logical do
  @moduledoc """
  Logical (null-aware) view of `Arrow.Array` columns.

  Two Arrow arrays are *logically equal* if, for each slot, both are
  null or both carry the same value. Byte-level differences that don't
  affect that observation — trailing junk bits in a validity bitmap,
  arbitrary content at null positions in a value buffer, two equivalent
  encodings of the same logical value — should not register as a
  difference.

  The canonical Elixir representation of an array is the list
  `Arrow.Array.to_list/2` returns (`to_list/2` here is the same function):

      to_list(int32_array)   #=> [1, nil, 3, nil, 5]
      to_list(utf8_array)    #=> ["foo", nil, "bar"]
      to_list(list_array)    #=> [[1, 2], [], [3, nil, 5]]
      to_list(struct_array)  #=> [[1, "a"], [2, nil], nil]

  Equality is then `to_list(a) == to_list(b)` between arrays of the same
  type. `equal?/2`, `arrays_equal?/2`, and `batches_equal?/2` are
  shortcuts.

  Caveats:

  - Field names are not preserved for `:struct` slots — children are
    represented positionally so two equivalent arrays compare equal
    without needing the schema. Use `to_list/1` plus the schema if you
    want field-named output.
  - `:floating_point` slots holding NaN or an infinity are the atoms
    `:nan`, `:infinity` and `:neg_infinity`, since BEAM floats cannot
    hold those values. They compare like any other term: a NaN slot *is*
    equal to a NaN slot (`:nan == :nan`), unlike IEEE-754 comparison, and
    all NaN bit patterns (sign, payload, quiet or signalling) are the one
    `:nan`. So two float columns with NaNs in the same slots are
    logically equal. `0.0` and `-0.0` also compare equal, as floats do
    under `==`.
  - `:decimal` values are returned as their *unscaled* integer.
    Scale/precision are properties of the type, not the value.
  """

  alias Arrow.Array

  @typedoc "Dictionary registry: id → dictionary values array."
  @type dictionaries :: %{optional(non_neg_integer()) => Array.t()}

  @doc """
  Converts an array into a list of native Elixir values, with `nil` for
  null slots. Pass a `dictionaries` registry to resolve dictionary-encoded
  columns to their dictionary values.

  This is `Arrow.Array.to_list/2`; see there for the value of each type.
  """
  @spec to_list(Array.t(), dictionaries()) :: [term()]
  defdelegate to_list(array, dictionaries \\ %{}), to: Array

  @doc """
  True iff two arrays are logically equal, given their dictionary
  registries: they have the same type and the same `to_list/2` values.

  "The same type" covers the whole array tree. An array's `type` does not
  include the types of its children (those are on the schema's fields), so
  the child arrays of `:list`, `:large_list`, `:fixed_size_list`, `:map`
  and `:struct` arrays are compared type by type, recursively: a list of
  `int32` is not equal to a list of `int64` holding the same numbers.

  Two dictionary-encoded columns are compared by the type of their
  dictionaries' values and by their resolved values; the index type, the
  dictionary id and the order of the dictionary entries are encoding
  details and do not matter. A dictionary-encoded column is never equal to
  a plain one.
  """
  @spec arrays_equal?(Array.t(), Array.t(), dictionaries(), dictionaries()) :: boolean()
  def arrays_equal?(a, b, dicts_a \\ %{}, dicts_b \\ %{}) do
    same_types?(a, b, dicts_a, dicts_b) and to_list(a, dicts_a) == to_list(b, dicts_b)
  end

  @doc """
  True iff two record batches are logically equal.

  Schemas are compared via `schemas_equivalent?/2`, which treats
  dictionary IDs as opaque labels — producers may assign different IDs
  to semantically-identical dictionaries. The optional registries are
  used to resolve dictionary-encoded columns to their values during
  comparison.
  """
  @spec batches_equal?(
          Arrow.record_batch(),
          Arrow.record_batch(),
          dictionaries(),
          dictionaries()
        ) :: boolean()
  def batches_equal?(
        %{schema: _, columns: _} = a,
        %{schema: _, columns: _} = b,
        dicts_a \\ %{},
        dicts_b \\ %{}
      ) do
    schemas_equivalent?(a.schema, b.schema) and
      a.length == b.length and
      length(a.columns) == length(b.columns) and
      a.columns
      |> Enum.zip(b.columns)
      |> Enum.all?(fn {x, y} -> arrays_equal?(x, y, dicts_a, dicts_b) end)
  end

  @doc """
  True iff a complete payload (schema + dictionaries + batches) is
  logically equivalent to another. Dictionary encoding details are
  not compared directly: ID assignment, dictionary entry order, and
  unreferenced dictionary entries may all differ between the two
  sides, provided the *resolved* per-slot values agree.
  """
  @spec payloads_equivalent?(
          %{
            schema: Arrow.schema(),
            dictionaries: dictionaries(),
            batches: [Arrow.record_batch()]
          },
          %{
            schema: Arrow.schema(),
            dictionaries: dictionaries(),
            batches: [Arrow.record_batch()]
          }
        ) :: boolean()
  def payloads_equivalent?(
        %{schema: sa, dictionaries: da, batches: ba},
        %{schema: sb, dictionaries: db, batches: bb}
      ) do
    schemas_equivalent?(sa, sb) and
      length(ba) == length(bb) and
      dictionaries_equivalent_via_schemas?(sa, da, sb, db) and
      Enum.zip(ba, bb)
      |> Enum.all?(fn {x, y} -> batches_equal?(x, y, da, db) end)
  end

  @doc """
  True iff two schemas describe the same logical shape.

  Identical to `==` except that:

  - A field's `dictionary.id` is treated as an opaque label: two
    fields where one has `dictionary.id = 0` and the other has
    `dictionary.id = 7` are still equivalent provided the rest of
    their dictionary annotation (index_type, is_ordered) and
    surrounding field structure agrees.
  - The names of a Map field's children (the entries struct and its
    key/value fields) are ignored — per the spec they are
    recommendations, not part of the logical type.

  Use `==` instead if you need strict structural equality.
  """
  @spec schemas_equivalent?(Arrow.schema(), Arrow.schema()) :: boolean()
  def schemas_equivalent?(%{fields: _, metadata: _} = a, %{fields: _, metadata: _} = b) do
    fields_equivalent?(a.fields, b.fields) and a.metadata == b.metadata
  end

  @doc """
  True iff every dictionary-encoded field's dictionary is *resolvable*
  in both registries, given the schemas referring to them.

  Walks the field tree of both schemas in parallel; for every
  dict-encoded field pair, checks that the corresponding dictionary is
  present in each registry under the *field's* ID. ID values themselves
  are never compared directly, and the dictionary arrays are *not*
  compared element-wise — two payloads carrying permuted or superset
  dictionaries with correspondingly adjusted indices encode the same
  logical values, so the value-level comparison is left to
  `batches_equal?/4`, which resolves indices through the registries.
  This mirrors the official Arrow integration comparison, which
  compares resolved values only.
  """
  @spec dictionaries_equivalent_via_schemas?(
          Arrow.schema(),
          dictionaries(),
          Arrow.schema(),
          dictionaries()
        ) :: boolean()
  def dictionaries_equivalent_via_schemas?(%{fields: _} = sa, da, %{fields: _} = sb, db) do
    sa.fields
    |> Enum.zip(sb.fields)
    |> Enum.flat_map(fn {a, b} -> field_dict_id_pairs(a, b) end)
    |> Enum.all?(fn {id_a, id_b} ->
      Map.has_key?(da, id_a) and Map.has_key?(db, id_b)
    end)
  end

  @doc """
  Registry-less logical equality. A pair of record batches (maps with
  `:schema` and `:columns`) dispatches to `batches_equal?/2`; any other
  pair of maps is taken to be arrays and dispatches to
  `arrays_equal?/2`. Neither path takes dictionary registries, so
  inputs containing dictionary-encoded columns raise — use
  `arrays_equal?/4` or `batches_equal?/4` with registries instead.
  """
  @spec equal?(term(), term()) :: boolean()
  def equal?(%{schema: _, columns: _} = a, %{schema: _, columns: _} = b),
    do: batches_equal?(a, b)

  def equal?(a, b) when is_map(a) and is_map(b), do: arrays_equal?(a, b)

  ## ---------------------------------------------------------------------
  ## Schema walking helpers
  ## ---------------------------------------------------------------------

  defp fields_equivalent?(list_a, list_b) when length(list_a) == length(list_b) do
    list_a
    |> Enum.zip(list_b)
    |> Enum.all?(fn {a, b} -> field_equivalent?(a, b) end)
  end

  defp fields_equivalent?(_, _), do: false

  defp field_equivalent?(a, b, ignore_name? \\ false)

  defp field_equivalent?(a, b, ignore_name?) do
    (ignore_name? or a.name == b.name) and
      a.type == b.type and
      a.nullable == b.nullable and
      a.metadata == b.metadata and
      children_equivalent?(a, b) and
      dictionary_encoding_equivalent?(a.dictionary, b.dictionary)
  end

  # The names of a Map field's children — the entries struct and its
  # key/value fields — are recommendations ("entries"/"key"/"value"),
  # not part of the logical type; the reference C++ comparison ignores
  # them (`MapType` equality with `check_metadata = false`). Compare
  # those two levels name-insensitively; everything beneath the key and
  # value fields is compared in full again.
  defp children_equivalent?(
         %{type: %{name: :map}, children: [entries_a]},
         %{type: %{name: :map}, children: [entries_b]}
       ) do
    field_equivalent_below_map?(entries_a, entries_b)
  end

  defp children_equivalent?(%{type: %{name: :map}}, %{type: %{name: :map}}), do: false

  defp children_equivalent?(a, b), do: fields_equivalent?(a.children, b.children)

  defp field_equivalent_below_map?(a, b) do
    a.type == b.type and
      a.nullable == b.nullable and
      a.metadata == b.metadata and
      dictionary_encoding_equivalent?(a.dictionary, b.dictionary) and
      length(a.children) == length(b.children) and
      a.children
      |> Enum.zip(b.children)
      |> Enum.all?(fn {x, y} -> field_equivalent?(x, y, true) end)
  end

  defp dictionary_encoding_equivalent?(nil, nil), do: true

  defp dictionary_encoding_equivalent?(%{index_type: _} = a, %{index_type: _} = b) do
    a.index_type == b.index_type and a.is_ordered == b.is_ordered
  end

  defp dictionary_encoding_equivalent?(_, _), do: false

  # Returns a flat list of {id_in_a, id_in_b} for every dict-encoded
  # field pair across the parallel field trees.
  defp field_dict_id_pairs(%{dictionary: nil} = a, %{dictionary: nil} = b) do
    a.children
    |> Enum.zip(b.children)
    |> Enum.flat_map(fn {x, y} -> field_dict_id_pairs(x, y) end)
  end

  defp field_dict_id_pairs(%{dictionary: %{id: ida}} = a, %{dictionary: %{id: idb}} = b) do
    [
      {ida, idb}
      | a.children
        |> Enum.zip(b.children)
        |> Enum.flat_map(fn {x, y} -> field_dict_id_pairs(x, y) end)
    ]
  end

  defp field_dict_id_pairs(_, _), do: []

  ## ---------------------------------------------------------------------
  ## Internals
  ## ---------------------------------------------------------------------

  # What `arrays_equal?/4` requires to agree before comparing values: the
  # logical type at every level of the array tree. For dictionary-encoded
  # columns that is the type of the dictionary values; a dictionary missing
  # from its registry is left for `to_list/2` to report.
  defp same_types?(%{dictionary_id: id_a}, %{dictionary_id: id_b}, dicts_a, dicts_b) do
    case {dicts_a, dicts_b} do
      {%{^id_a => a}, %{^id_b => b}} -> same_types?(a, b, dicts_a, dicts_b)
      _ -> true
    end
  end

  defp same_types?(%{type: type} = a, %{type: type} = b, dicts_a, dicts_b) do
    case {a, b} do
      {%{values: %{} = child_a}, %{values: %{} = child_b}} ->
        same_types?(child_a, child_b, dicts_a, dicts_b)

      {%{children: children_a}, %{children: children_b}} ->
        length(children_a) == length(children_b) and
          children_a
          |> Enum.zip(children_b)
          |> Enum.all?(fn {x, y} -> same_types?(x, y, dicts_a, dicts_b) end)

      _ ->
        true
    end
  end

  defp same_types?(_a, _b, _dicts_a, _dicts_b), do: false
end
