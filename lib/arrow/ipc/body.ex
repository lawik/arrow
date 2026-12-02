# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.Ipc.Body do
  @moduledoc """
  Encodes and decodes the body bytes of an Arrow IPC RecordBatch.

  An Arrow IPC body is the concatenation of every column's raw buffers
  (`validity`, `offsets`, `values`, ...) in depth-first preorder, each
  padded to an 8-byte boundary. The associated RecordBatch metadata
  describes the body as two parallel flat lists:

  - `nodes` — one `FieldNode` per *physical* array (each nested array
    contributes its own node), carrying `length` and `null_count`.
  - `buffers` — one `Buffer` per *physical* buffer, carrying the byte
    `offset` into the body and the byte `length`.

  This module owns the walking order, the per-type buffer set, and the
  alignment padding. It does not own the FlatBuffers encoding of those
  descriptors — that's the internal `Ipc.Metadata` module.

  ## Per-layout buffer set

  Which buffers an array contributes is decided by the layout of its type
  (`Arrow.Type.layout/1`); every array contributes one node.

      :null             0 buffers
      :bool             [validity, values]  (both bitmaps)
      :fixed_width      [validity, values]
      :variable_binary  [validity, offsets, values]
      :list             [validity, offsets]  + 1 child array
      :fixed_size_list  [validity]           + 1 child array
      :struct           [validity]           + N child arrays

  A dictionary-encoded column contributes the node and buffers of its
  indices array; the dictionary values travel separately.

  ## Copies

  Encoding without compression never copies buffer contents: the body
  returned by `encode_to_iodata/2` is a list of the caller's own buffer
  binaries interleaved with alignment padding. Decoding never copies
  either: the buffers of a decoded array are sub-binaries of the body.

  ## Compression

  With the `:compression` option every buffer is compressed on its own
  (`BodyCompressionMethod.BUFFER`): the body then consists of new
  binaries, and the result carries the `compression` to record in the
  RecordBatch metadata. A buffer that does not shrink is stored as it is
  (by reference) behind its 8-byte prefix, and when the compressed body
  as a whole is not smaller than the plain one, the plain body is
  returned instead, with `compression: nil`.

  ## Validation

  Both directions run `Arrow.validate/2`. `encode_to_iodata/2` raises
  `ArgumentError` for a batch that fails it; `decode/6` raises
  `Arrow.DecodeError` (kind `:malformed`) when the descriptors point
  outside the body, when there are too few or too many of them for the
  schema, or when the arrays they describe fail validation.
  """

  alias Arrow.Ipc.Compression

  @alignment 8
  @default_max_rows 2_147_483_647

  @typedoc "FieldNode descriptor — a per-array stats entry."
  @type node_desc :: %{length: non_neg_integer(), null_count: non_neg_integer()}

  @typedoc "Buffer descriptor — a per-buffer (offset, length) into the body."
  @type buffer_desc :: %{offset: non_neg_integer(), length: non_neg_integer()}

  @typedoc "The result of `encode/1`: descriptors plus the concatenated body bytes."
  @type encoded :: %{
          length: non_neg_integer(),
          nodes: [node_desc()],
          buffers: [buffer_desc()],
          body: binary()
        }

  @typedoc """
  The result of `encode_to_iodata/2`: descriptors plus the body as iodata
  and its size in bytes, and the `BodyCompression` table for the
  RecordBatch metadata (`nil` for a plain body).
  """
  @type encoded_iodata :: %{
          length: non_neg_integer(),
          nodes: [node_desc()],
          buffers: [buffer_desc()],
          body: iodata(),
          body_length: non_neg_integer(),
          compression: compression()
        }

  @typedoc "What an encoded body is compressed with: `nil` when it is not."
  @type compression :: nil | %{codec: :LZ4_FRAME | :ZSTD, method: :BUFFER}

  @typedoc """
  Options of `encode_to_iodata/2` and `encode_array_to_iodata/3`:

  - `:compression` — `:lz4_frame`, `:zstd` (OTP 28 or later) or `nil`
    (default): the codec the buffers of the body are compressed with;
  - `:compression_level` — the ZSTD level, an integer (default: ZSTD's
    own). LZ4 has no levels.
  """
  @type encode_opts :: [
          compression: :lz4_frame | :zstd | nil,
          compression_level: integer() | nil
        ]

  @typedoc """
  Options of `decode/6` and `decode_array_buffers/5`:

  - `:validate` — the `Arrow.validate/2` level to check the result at
    (default `:basic`);
  - `:dictionaries` — the dictionary registry the `:full` level checks
    indices against;
  - `:max_rows` — the largest length a batch or any array in it may
    declare (default #{@default_max_rows}, the largest every Arrow
    implementation has to support), or `:infinity`;
  - `:copy` — whether to copy every buffer out of the body
    (`Arrow.Array.copy/1`; default `false`).

  `:max_message_size` may be present as well; it is the business of the
  callers.
  """
  @type decode_opts :: [
          validate: :basic | :full,
          dictionaries: %{optional(non_neg_integer()) => Arrow.Array.t()} | nil,
          max_rows: pos_integer() | :infinity,
          copy: boolean(),
          max_message_size: pos_integer() | :infinity
        ]

  @doc false
  # Checks the options the public decoders (`Arrow.Ipc.Stream`,
  # `Arrow.Ipc.File`) pass through to this module and fills in their
  # defaults. Raises `ArgumentError`.
  @spec decode_options!(keyword()) :: decode_opts()
  def decode_options!(opts) do
    opts =
      Keyword.validate!(opts,
        validate: :basic,
        max_rows: @default_max_rows,
        copy: false,
        max_message_size: :infinity
      )

    check_limit!(:max_rows, opts[:max_rows])
    check_limit!(:max_message_size, opts[:max_message_size])

    cond do
      opts[:validate] not in [:basic, :full] ->
        raise ArgumentError, ":validate must be :basic or :full, got #{inspect(opts[:validate])}"

      not is_boolean(opts[:copy]) ->
        raise ArgumentError, ":copy must be a boolean, got #{inspect(opts[:copy])}"

      true ->
        opts
    end
  end

  defp check_limit!(_name, :infinity), do: :ok
  defp check_limit!(_name, limit) when is_integer(limit) and limit > 0, do: :ok

  defp check_limit!(name, other) do
    raise ArgumentError,
          "#{inspect(name)} must be a positive integer or :infinity, got #{inspect(other)}"
  end

  @doc false
  # Checks the options the public encoders (`Arrow.Ipc.Stream`,
  # `Arrow.Ipc.File`) pass through to this module, so that a codec this
  # runtime cannot compress with is refused where the option is given
  # and not at the first batch. Raises `ArgumentError`.
  @spec encode_options!(keyword()) :: encode_opts()
  def encode_options!([]), do: []

  def encode_options!(opts) do
    opts = Keyword.validate!(opts, compression: nil, compression_level: nil)
    level = opts[:compression_level]

    if not (is_nil(level) or is_integer(level)) do
      raise ArgumentError, ":compression_level must be an integer, got #{inspect(level)}"
    end

    case opts[:compression] do
      nil ->
        []

      codec when codec in [:lz4_frame, :zstd] ->
        # Raises for ZSTD on a runtime without it.
        _ = Compression.compress_body(codec, [])
        opts

      other ->
        raise ArgumentError,
              ":compression must be :lz4_frame, :zstd or nil, got #{inspect(other)}"
    end
  end

  @doc """
  Walks `batch`'s columns and produces the body plus the parallel `nodes`
  and `buffers` lists. Without compression the body is iodata made of the
  batch's own buffer binaries and padding; nothing is copied.

  Raises `ArgumentError` when the batch does not pass `Arrow.validate/1`,
  for an unknown `:compression`, and for `:zstd` on an OTP release
  without the `:zstd` module.
  """
  @spec encode_to_iodata(Arrow.record_batch(), encode_opts()) :: encoded_iodata()
  def encode_to_iodata(batch, opts \\ []) do
    validate!(batch, [])
    acc = Enum.reduce(batch.columns, {[], [], [], 0}, &encode_array/2)
    acc |> finish_encode() |> compress(opts) |> Map.put(:length, batch.length)
  end

  @doc """
  Like `encode_to_iodata/2` without options, with the body flattened into one binary
  (which copies it once).
  """
  @spec encode(Arrow.record_batch()) :: encoded()
  def encode(batch), do: batch |> encode_to_iodata() |> flatten_body()

  @doc """
  Encodes a single array's buffers (no surrounding record batch). Used by
  the IPC layer to produce a DictionaryBatch body.

  Raises `ArgumentError` when the array does not pass `Arrow.validate/2`
  — against `field` when one is given, otherwise against its own type.
  """
  @spec encode_array_to_iodata(Arrow.Array.t(), Arrow.field() | nil, encode_opts()) :: %{
          nodes: [node_desc()],
          buffers: [buffer_desc()],
          body: iodata(),
          body_length: non_neg_integer(),
          compression: compression()
        }
  def encode_array_to_iodata(array, field \\ nil, opts \\ []) do
    validate!(array, field: field)
    array |> encode_array({[], [], [], 0}) |> finish_encode() |> compress(opts)
  end

  @doc """
  Like `encode_array_to_iodata/2`, with the body flattened into one binary.
  """
  @spec encode_array(Arrow.Array.t()) ::
          %{nodes: [node_desc()], buffers: [buffer_desc()], body: binary()}
  def encode_array(array), do: array |> encode_array_to_iodata() |> flatten_body()

  @doc """
  Decodes a single array out of pre-extracted descriptors + body bytes.
  Used by the IPC layer for DictionaryBatch decoding.

  Raises `Arrow.DecodeError`, see `decode/6`.
  """
  @spec decode_array_buffers(
          Arrow.field(),
          [node_desc()],
          [buffer_desc()],
          binary(),
          decode_opts()
        ) ::
          Arrow.Array.t()
  def decode_array_buffers(field, nodes, buffers, body, opts \\ []) when is_binary(body) do
    check_rows!(nodes, max_rows(opts))
    {array, rest} = decode_array(field, {nodes, buffers}, body)
    check_consumed!(rest)
    check_decoded!(array, [field: field] ++ validate_opts(opts))
    if opts[:copy], do: copy!(array, &Arrow.Array.copy/1, field: field), else: array
  end

  @doc """
  Reverses `encode/1`: takes the schema, row count, and the descriptor +
  body produced by an encoder (ours or another implementation), and
  reconstructs the record batch. The buffers of the result are
  sub-binaries of `body`, unless the `:copy` option is set.

  Raises `Arrow.DecodeError`: kind `:unsupported` for a type whose
  parameters this library has no layout for and for a length beyond
  `:max_rows`, kind `:malformed` for everything else (see the module
  documentation).
  """
  @spec decode(
          Arrow.schema(),
          non_neg_integer(),
          [node_desc()],
          [buffer_desc()],
          binary(),
          decode_opts()
        ) :: Arrow.record_batch()
  def decode(%{fields: fields} = schema, length, nodes, buffers, body, opts \\ [])
      when is_binary(body) do
    check_rows!([%{length: length} | nodes], max_rows(opts))
    {columns, rest} = Enum.map_reduce(fields, {nodes, buffers}, &decode_array(&1, &2, body))
    check_consumed!(rest)
    batch = %{schema: schema, length: length, columns: columns}
    check_decoded!(batch, validate_opts(opts))

    if opts[:copy],
      do:
        copy!(batch, &%{&1 | columns: Enum.map(&1.columns, fn c -> Arrow.Array.copy(c) end)}, []),
      else: batch
  end

  ## ---------------------------------------------------------------------
  ## Encode walk
  ## ---------------------------------------------------------------------

  defp validate!(subject, opts) do
    case Arrow.validate(subject, opts) do
      :ok -> :ok
      {:error, reason} -> raise ArgumentError, "cannot encode: " <> reason
    end
  end

  defp finish_encode({nodes_rev, buffers_rev, body_rev, total}) do
    %{
      nodes: Enum.reverse(nodes_rev),
      buffers: Enum.reverse(buffers_rev),
      body: Enum.reverse(body_rev),
      body_length: total
    }
  end

  defp flatten_body(%{body: body} = encoded) do
    encoded |> Map.drop([:body_length, :compression]) |> Map.put(:body, IO.iodata_to_binary(body))
  end

  # Compresses the buffers of a finished body, each on its own, and keeps
  # the result when the body got smaller. Otherwise — every buffer was
  # stored, or what the others saved does not pay for the 8-byte
  # prefixes — the plain body is written: it is smaller, and a reader
  # uses it without a copy.
  defp compress(encoded, opts) do
    case Keyword.get(opts, :compression) do
      nil ->
        Map.put(encoded, :compression, nil)

      codec ->
        {buffers, body, body_length} =
          Compression.compress_body(
            codec,
            body_buffers(encoded.buffers, encoded.body),
            level: Keyword.get(opts, :compression_level)
          )

        if body_length < encoded.body_length do
          %{
            nodes: encoded.nodes,
            buffers: buffers,
            body: body,
            body_length: body_length,
            compression: %{codec: fb_codec(codec), method: :BUFFER}
          }
        else
          Map.put(encoded, :compression, nil)
        end
    end
  end

  defp fb_codec(:lz4_frame), do: :LZ4_FRAME
  defp fb_codec(:zstd), do: :ZSTD

  # The buffers of a plain body, one per descriptor: push_buffer/3 put
  # nothing into the body for an empty buffer, and the data followed by
  # its padding, if it needs any, for every other.
  defp body_buffers([], []), do: []
  defp body_buffers([%{length: 0} | descs], body), do: [<<>> | body_buffers(descs, body)]

  defp body_buffers([%{length: length} | descs], [data | body]) do
    body = if padding(length) == 0, do: body, else: tl(body)
    [data | body_buffers(descs, body)]
  end

  # The body for a dictionary-encoded column is just the indices. The
  # dictionary values travel separately as a DictionaryBatch.
  defp encode_array(%{dictionary_id: _, indices: indices}, acc), do: encode_array(indices, acc)

  defp encode_array(%{type: type} = array, acc) do
    {layout, param} = Arrow.physical(type)
    encode_layout(layout, param, array, acc)
  end

  # Every buffer is written at exactly the size its array's length calls
  # for (validation guarantees it is at least that long); only the values
  # of a variable-size binary array are written whole.
  defp encode_layout(:null, _param, %{length: n}, {ns, bs, body, off}) do
    {[node(n, n) | ns], bs, body, off}
  end

  defp encode_layout(:bool, _param, a, acc) do
    acc
    |> push_node_and_validity(a)
    |> push_buffer(a.values, bitmap_size(a.length))
  end

  defp encode_layout(:fixed_width, width, a, acc) do
    acc
    |> push_node_and_validity(a)
    |> push_buffer(a.values, a.length * width)
  end

  defp encode_layout(:variable_binary, width, a, acc) do
    acc
    |> push_node_and_validity(a)
    |> push_buffer(a.offsets, (a.length + 1) * width)
    |> push_buffer(a.values, byte_size(a.values))
  end

  defp encode_layout(:list, width, a, acc) do
    encode_array(
      a.values,
      acc
      |> push_node_and_validity(a)
      |> push_buffer(a.offsets, (a.length + 1) * width)
    )
  end

  defp encode_layout(:fixed_size_list, _param, a, acc) do
    encode_array(a.values, push_node_and_validity(acc, a))
  end

  defp encode_layout(:struct, _param, a, acc) do
    Enum.reduce(a.children, push_node_and_validity(acc, a), &encode_array/2)
  end

  defp node(length, null_count), do: %{length: length, null_count: null_count}

  defp push_node_and_validity({ns, bs, body, off}, a) do
    push_buffer(
      {[node(a.length, a.null_count) | ns], bs, body, off},
      a.validity,
      bitmap_size(a.length)
    )
  end

  # Omitted buffer (typically validity for null_count = 0). The Arrow spec
  # still requires an entry in the buffers vector; record it as a
  # zero-length buffer at the current offset.
  defp push_buffer({ns, bs, body, off}, nil, _len) do
    {ns, [%{offset: off, length: 0} | bs], body, off}
  end

  defp push_buffer({ns, bs, body, off}, _bin, 0) do
    {ns, [%{offset: off, length: 0} | bs], body, off}
  end

  # The descriptor records `len` and the walk advances by `len + pad`, so
  # exactly `len` bytes are appended. Validation guarantees the binary is
  # at least that long; a longer one is spec-legal (alignment padding
  # retained on a bitmap, say) and contributes a sub-binary — still no
  # copy.
  defp push_buffer({ns, bs, body, off}, bin, len) do
    data = if byte_size(bin) > len, do: binary_part(bin, 0, len), else: bin
    desc = %{offset: off, length: len}

    case padding(len) do
      0 -> {ns, [desc | bs], [data | body], off + len}
      pad -> {ns, [desc | bs], [<<0::size(pad)-unit(8)>>, data | body], off + len + pad}
    end
  end

  defp bitmap_size(length), do: div(length + 7, 8)

  defp padding(len), do: rem(@alignment - rem(len, @alignment), @alignment)

  ## ---------------------------------------------------------------------
  ## Decode walk
  ## ---------------------------------------------------------------------

  defp validate_opts(opts) do
    [
      level: Keyword.get(opts, :validate, :basic),
      dictionaries: Keyword.get(opts, :dictionaries)
    ]
  end

  defp max_rows(opts), do: Keyword.get(opts, :max_rows, @default_max_rows)

  # Row counts are checked before anything is decoded. Most arrays cannot
  # declare more rows than the body has bits, but a null array, a struct
  # without members or a list of zero-size items has no buffer whose size
  # grows with its length: a few bytes can declare 2^62 rows, which
  # nothing that walks the rows afterwards would survive.
  defp check_rows!(_nodes, :infinity), do: :ok

  defp check_rows!(nodes, max) do
    Enum.each(nodes, fn
      %{length: length} when is_integer(length) and length > max ->
        unsupported!(
          "an array or record batch of #{length} rows exceeds the decoder's :max_rows " <>
            "of #{max} (the length is corrupt, or the limit needs raising)"
        )

      _node ->
        :ok
    end)
  end

  defp check_decoded!(subject, opts) do
    case Arrow.validate(subject, opts) do
      :ok -> :ok
      {:error, reason} -> malformed!(reason)
    end
  end

  # A copy is compact: it follows the offsets of a nested array into its
  # child, which the :basic level of validation has not looked at beyond
  # the first and the last. Offsets that leave the child are found here
  # (the copy raises, or is not a valid array), not returned.
  defp copy!(subject, copy, validate_opts) do
    copied =
      try do
        copy.(subject)
      rescue
        error in ArgumentError ->
          malformed!("the offsets of a nested array leave its child: " <> error.message)
      end

    check_decoded!(copied, validate_opts)
    copied
  end

  defp check_consumed!({[], []}), do: :ok

  defp check_consumed!({nodes, buffers}) do
    malformed!(
      "#{safe_length(nodes)} field nodes and #{safe_length(buffers)} buffers are left over " <>
        "after decoding every field of the schema"
    )
  end

  defp safe_length(list) when is_list(list), do: length(list)
  defp safe_length(_other), do: "?"

  # Decode the indices with the field's index type, then wrap them as a
  # dictionary column.
  defp decode_array(%{dictionary: %{id: id, index_type: index_type}} = field, descs, body) do
    if not match?({:fixed_width, _}, Arrow.physical(index_type)) or index_type.name != :int do
      unsupported!("dictionary index type #{inspect(index_type)} of field #{inspect(field.name)}")
    end

    indices_field = %{field | type: index_type, children: [], dictionary: nil}
    {indices, descs} = decode_array(indices_field, descs, body)
    {%{dictionary_id: id, indices: indices}, descs}
  end

  defp decode_array(%{type: type} = field, descs, body) do
    case Arrow.physical(type) do
      {layout, _param} ->
        {node, descs} = pop_node!(descs, field)
        decode_layout(layout, field, node, descs, body)

      :error ->
        unsupported!("type #{inspect(type)} of field #{inspect(field.name)}")
    end
  end

  defp decode_layout(:null, %{type: type}, n, descs, _body) do
    {%{type: type, length: n.length, null_count: n.length}, descs}
  end

  # The array maps are written out as literals, one per layout: maps built
  # from a literal share one key tuple between all arrays of the layout.
  defp decode_layout(layout, %{type: type} = field, n, {nodes, [v, d | buffers]}, body)
       when layout in [:bool, :fixed_width] do
    {%{
       type: type,
       length: n.length,
       null_count: n.null_count,
       validity: take_validity(body, v, n.null_count, field),
       values: slice!(body, d, field)
     }, {nodes, buffers}}
  end

  defp decode_layout(
         :variable_binary,
         %{type: type} = field,
         n,
         {nodes, [v, o, d | buffers]},
         body
       ) do
    {%{
       type: type,
       length: n.length,
       null_count: n.null_count,
       validity: take_validity(body, v, n.null_count, field),
       offsets: offsets!(body, o, n, field),
       values: slice!(body, d, field)
     }, {nodes, buffers}}
  end

  # List, LargeList and Map (whose single child is the entries struct).
  defp decode_layout(
         :list,
         %{type: type, children: [child_field]} = field,
         n,
         {nodes, [v, o | buffers]},
         body
       ) do
    {child, descs} = decode_array(child_field, {nodes, buffers}, body)

    {%{
       type: type,
       length: n.length,
       null_count: n.null_count,
       validity: take_validity(body, v, n.null_count, field),
       offsets: offsets!(body, o, n, field),
       values: child
     }, descs}
  end

  defp decode_layout(
         :fixed_size_list,
         %{type: type, children: [child_field]} = field,
         n,
         {nodes, [v | buffers]},
         body
       ) do
    {child, descs} = decode_array(child_field, {nodes, buffers}, body)

    {%{
       type: type,
       length: n.length,
       null_count: n.null_count,
       validity: take_validity(body, v, n.null_count, field),
       values: child
     }, descs}
  end

  defp decode_layout(
         :struct,
         %{type: type, children: child_fields} = field,
         n,
         {nodes, [v | buffers]},
         body
       ) do
    {children, descs} =
      Enum.map_reduce(child_fields, {nodes, buffers}, &decode_array(&1, &2, body))

    {%{
       type: type,
       length: n.length,
       null_count: n.null_count,
       validity: take_validity(body, v, n.null_count, field),
       children: children
     }, descs}
  end

  # A supported layout, but the descriptors or the field do not have the
  # shape it requires: say which.
  defp decode_layout(layout, %{children: children} = field, _n, {_nodes, buffers}, _body) do
    needed = buffer_count(layout)

    if layout in [:list, :fixed_size_list] and not match?([_], children) do
      malformed!(
        "field #{inspect(field.name)} of type #{inspect(field.type)} must have exactly one " <>
          "child field, it has #{length(children)}"
      )
    end

    malformed!(
      "the record batch has too few buffers: field #{inspect(field.name)} of type " <>
        "#{inspect(field.type)} needs #{needed}, #{safe_length(buffers)} are left"
    )
  end

  defp buffer_count(:variable_binary), do: 3
  defp buffer_count(layout) when layout in [:bool, :fixed_width, :list], do: 2
  defp buffer_count(layout) when layout in [:fixed_size_list, :struct], do: 1

  ## ---------------------------------------------------------------------
  ## Decode helpers
  ## ---------------------------------------------------------------------

  defp pop_node!({[%{length: _, null_count: _} = node | nodes], buffers}, _field),
    do: {node, {nodes, buffers}}

  defp pop_node!(_descs, field) do
    malformed!(
      "the record batch has too few field nodes: none is left for field " <>
        "#{inspect(field.name)} of type #{inspect(field.type)}"
    )
  end

  # A validity buffer is only consulted when the node reports nulls.
  defp take_validity(_body, _desc, 0, _field), do: nil

  defp take_validity(_body, %{length: 0}, null_count, field) do
    malformed!(
      "validity buffer of field #{inspect(field.name)} has zero declared length but the " <>
        "node claims #{null_count} nulls"
    )
  end

  defp take_validity(body, desc, _null_count, field), do: slice!(body, desc, field)

  # Arrow allows a zero-row array to carry an empty offsets buffer where
  # the layout otherwise calls for one entry; give it that entry so that
  # every decoded offsets buffer holds `length + 1` of them.
  defp offsets!(_body, %{length: 0}, %{length: 0}, %{type: type}) do
    {_layout, width} = Arrow.physical(type)
    <<0::size(width)-unit(8)>>
  end

  defp offsets!(body, desc, _node, field), do: slice!(body, desc, field)

  defp slice!(body, %{offset: offset, length: length}, _field)
       when is_integer(offset) and is_integer(length) and offset >= 0 and length >= 0 and
              offset + length <= byte_size(body) do
    binary_part(body, offset, length)
  end

  defp slice!(body, %{offset: offset, length: length}, field) do
    malformed!(
      "a buffer of field #{inspect(field.name)} (offset #{inspect(offset)}, length " <>
        "#{inspect(length)}) lies outside the #{byte_size(body)}-byte body"
    )
  end

  defp slice!(_body, other, field) do
    malformed!("invalid buffer descriptor for field #{inspect(field.name)}: #{inspect(other)}")
  end

  @spec malformed!(String.t()) :: no_return()
  defp malformed!(message), do: raise(Arrow.DecodeError, kind: :malformed, message: message)

  @spec unsupported!(String.t()) :: no_return()
  defp unsupported!(what) do
    raise Arrow.DecodeError, kind: :unsupported, message: "unsupported: " <> what
  end
end
