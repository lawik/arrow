# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.Ipc.Stream do
  @moduledoc """
  Encodes and decodes the Arrow IPC streaming format.

  An Arrow stream is a sequence of length-prefixed *messages*, each of
  which carries a FlatBuffers-encoded `Message` metadata table and,
  optionally, a raw body of column buffers.

  ## Frame layout per message

      continuation marker (u32 0xFFFFFFFF, 4 bytes)
      metadata length     (i32 little-endian, 4 bytes)
      metadata bytes      (variable, padded to 8-byte boundary)
      body bytes          (variable, already 8-byte aligned per buffer codec)

  An end-of-stream marker is the continuation marker followed by a zero
  length: `0xFFFFFFFF 0x00000000`. A stream may also simply stop at a
  message boundary.

  Producers older than Arrow 0.15 wrote no continuation marker: the
  message started with the metadata length. The decoders here accept both
  framings, per message. The encoders only write the current one. (The
  *file* reader, `Arrow.Ipc.File`, does not accept the legacy framing.)

  ## Stream composition

  A well-formed Arrow stream is:

      <Schema message>
      <DictionaryBatch message>   (zero or more)
      <RecordBatch message>       (zero or more)
      <EOS>

  DictionaryBatch messages may also appear between record batches. A
  later one for an id that already has a dictionary *replaces* it for the
  record batches that follow. Delta dictionaries are rejected as
  unsupported.

  ## Whole streams

  `encode/3` and `decode/2` work on a complete stream held in memory.
  `encode_to_iodata/3` returns the same bytes as iodata that references
  the batches' own buffers — hand it to `:gen_tcp.send/2` or
  `File.write/2` as is; nothing is copied. `encode/3` flattens it, which
  is exactly one copy of the output.

  `decode/2` returns one dictionary registry for the whole stream, so it
  cannot represent a dictionary that is replaced after record batches
  that used the previous one: it returns an `:unsupported` error for such
  a stream rather than resolve the earlier batches against the wrong
  dictionary. Read those streams with the incremental decoder.

  ## Incremental decoding

  `decoder/1`, `feed/2` and `finish/1` decode a stream as its bytes
  arrive from a socket, a UART or a file, one message at a time:

      decoder = Arrow.Ipc.Stream.decoder()

      # for every chunk of bytes, of any size:
      {:ok, events, decoder} = Arrow.Ipc.Stream.feed(decoder, chunk)

      # when the source is exhausted:
      :ok = Arrow.Ipc.Stream.finish(decoder)

  `feed/2` returns the events completed by the chunk, in stream order:

  - `{:schema, schema}` — once, first.
  - `{:dictionary, id, values}` — a dictionary was defined or replaced.
  - `{:record_batch, batch, dictionaries}` — a record batch, together
    with the dictionary registry in effect *for that batch*. Resolve the
    batch's dictionary columns against this registry (for instance
    `Arrow.Array.to_list(column, dictionaries)`) and replacements are
    handled correctly without further bookkeeping.
  - `:end_of_stream` — the end-of-stream marker. Bytes fed afterwards are
    ignored.

  A chunk that ends inside a message yields no event for it; the decoder
  keeps the bytes and waits for more. It buffers the message in progress
  and nothing else, and the `:max_message_size` option bounds that: a
  message that declares itself larger is refused when its length is read,
  before its bytes are accepted. A message that arrives in several chunks
  is copied once, when it is complete; one that arrives within a single
  chunk is not copied at all.

  ## Memory: decoded buffers are sub-binaries

  Nothing is copied out of the input. The buffers of the arrays in an
  event are sub-binaries of that message, or of the chunk it arrived in
  when it arrived in one piece; those returned by `decode/2` are
  sub-binaries of the whole stream binary. A batch therefore keeps all of
  those bytes alive for as long as any of its buffers is referenced —
  keep one small column of every message and every message stays in
  memory.

  When decoded data outlives its input, pass `copy: true` to `decoder/1`
  or `decode/2` (every buffer is then copied out, once, as it is decoded),
  or call `Arrow.Array.copy/1` on the arrays that are kept.

  ## Compression

  Record batch and dictionary bodies compressed with `LZ4_FRAME` or
  `ZSTD` (per buffer, as Arrow defines it) are decompressed on reading;
  the arrays come out exactly as from an uncompressed stream. LZ4 is
  implemented here; ZSTD uses the `:zstd` module of OTP 28 and is an
  `:unsupported` error on older releases. The encoders do not compress.

  Decompression allocates the uncompressed body, which can be far larger
  than the message that carries it (ZSTD turns a few bytes into 128 KiB).
  `:max_message_size` therefore applies to the uncompressed body as well:
  the sizes the buffers declare are added up first, and a body over the
  limit is an `:unsupported` error before anything is decompressed.

  An error is returned as `{:error, %Arrow.DecodeError{}}` from `feed/2`,
  after the events that precede it in the stream have been delivered: if
  the failing chunk also completed earlier messages, their events are
  returned first and the error comes from the next `feed/2` or `finish/1`
  call. Always call `finish/1`: it also reports a stream that stopped in
  the middle of a message.

  ## Incremental encoding

  A stream is the concatenation of frames, each of which can be built on
  its own and written as soon as it exists:

      {schema_frame, _} = Arrow.Ipc.Stream.schema_message_frame(schema)
      {dictionary_frame, _, _} =
        Arrow.Ipc.Stream.dictionary_batch_message_frame(id, values, schema)
      {batch_frame, _, _} = Arrow.Ipc.Stream.record_batch_message_frame(batch)
      Arrow.Ipc.Stream.eos()

  Write the schema frame first, then one dictionary frame for every
  dictionary id the schema uses, then record batch frames as batches are
  produced, and `eos/0` last. Writing a dictionary frame for an id again
  later replaces that dictionary for the batches that follow. Every frame
  is iodata; nothing is flattened.

  ## Errors

  The decoders return `{:error, %Arrow.DecodeError{}}` with kind
  `:unsupported` (the input uses a feature this library does not read, or
  exceeds a limit of the decoder) or `:malformed` (the input is corrupt,
  truncated, or internally inconsistent); `Arrow.DecodeError` lists both.
  They do not raise for any input, the work of parsing metadata is bounded
  by its size, and everything they return has passed `Arrow.validate/2`.
  `decode!/2` raises the same error.

  The encoders raise `ArgumentError` for a batch or dictionary that does
  not pass `Arrow.validate/2`.
  """

  alias Arrow.Ipc.{Body, Compression, Metadata}

  @continuation 0xFFFFFFFF
  @alignment 8
  @default_max_rows 2_147_483_647
  @default_max_message_size 64 * 1024 * 1024

  @typedoc "Dictionary registry: dictionary id → values array."
  @type dictionaries :: %{optional(non_neg_integer()) => Arrow.Array.t()}

  @typedoc "Everything a decoded stream carries: schema, dictionary registry, batches."
  @type payload :: %{
          schema: Arrow.schema(),
          dictionaries: dictionaries(),
          batches: [Arrow.record_batch()]
        }

  @typedoc "An option of every decoder, see `decoder/1`."
  @type decode_option ::
          {:validate, :basic | :full}
          | {:max_rows, pos_integer() | :infinity}
          | {:max_message_size, pos_integer() | :infinity}
          | {:copy, boolean()}

  @typedoc "What `feed/2` yields, see the module documentation."
  @type event ::
          {:schema, Arrow.schema()}
          | {:dictionary, non_neg_integer(), Arrow.Array.t()}
          | {:record_batch, Arrow.record_batch(), dictionaries()}
          | :end_of_stream

  @typedoc """
  The state of an incremental decoder. `:schema` (`nil` until the Schema
  message has been read) and `:dictionaries` (the registry as of the last
  message read) may be inspected; the other keys are private.
  """
  @type decoder :: %{
          :schema => Arrow.schema() | nil,
          :dictionaries => dictionaries(),
          optional(atom()) => term()
        }

  ## ---------------------------------------------------------------------
  ## Whole streams
  ## ---------------------------------------------------------------------

  @doc """
  Builds a complete Arrow IPC stream from a schema, zero or more record
  batches and the dictionaries registry, as iodata.

  The iodata references the buffers of `batches` and `dictionaries`
  directly; no buffer is copied.

  Raises `ArgumentError` when a batch has another schema than `schema`,
  when a batch or dictionary does not pass `Arrow.validate/2`, or when
  the registry does not hold exactly the dictionary ids the schema uses.
  """
  @spec encode_to_iodata(Arrow.schema(), [Arrow.record_batch()], dictionaries()) :: iodata()
  def encode_to_iodata(%{fields: _, metadata: _} = schema, batches, dictionaries \\ %{})
      when is_list(batches) and is_map(dictionaries) do
    validate_dictionaries!(schema, dictionaries)
    {schema_frame, _meta_len} = schema_message_frame(schema)

    dictionary_frames =
      for {id, array} <- Enum.sort_by(dictionaries, &elem(&1, 0)) do
        {frame, _meta_len, _body_len} = dictionary_batch_message_frame(id, array, schema)
        frame
      end

    batch_frames =
      for batch <- batches do
        check_batch_schema!(batch, schema)
        {frame, _meta_len, _body_len} = record_batch_message_frame(batch)
        frame
      end

    [schema_frame, dictionary_frames, batch_frames, eos()]
  end

  @doc """
  Like `encode_to_iodata/3`, flattened into a binary. This is the only
  copy of the data the encoder makes.
  """
  @spec encode(Arrow.schema(), [Arrow.record_batch()], dictionaries()) :: binary()
  def encode(schema, batches, dictionaries \\ %{}),
    do: IO.iodata_to_binary(encode_to_iodata(schema, batches, dictionaries))

  @doc """
  Parses a complete Arrow IPC stream binary into `{:ok, %{schema:,
  dictionaries:, batches:}}` or `{:error, %Arrow.DecodeError{}}`.

  The buffers of the decoded arrays are sub-binaries of `binary` unless
  `:copy` is set: as long as any of them is referenced, all of `binary`
  stays in memory.

  Options: those of `decoder/1`, except that `:max_message_size` defaults
  to `:infinity` here — the stream is in memory already, so the limit only
  matters for what compressed bodies expand to.

  A stream that replaces a dictionary after record batches have used it
  is an `:unsupported` error here; see the module documentation.
  """
  @spec decode(binary(), [decode_option()]) ::
          {:ok, payload()} | {:error, Arrow.DecodeError.t()}
  def decode(binary, opts \\ []) when is_binary(binary) do
    decoder = decoder(Keyword.put_new(opts, :max_message_size, :infinity))

    with {:ok, events, decoder} <- feed(decoder, binary),
         :ok <- finish(decoder) do
      collect(events, %{schema: nil, dictionaries: %{}, batches: []})
    end
  end

  @doc """
  Like `decode/2`, but returns the payload directly and raises
  `Arrow.DecodeError` on failure.
  """
  @spec decode!(binary(), [decode_option()]) :: payload()
  def decode!(binary, opts \\ []) when is_binary(binary) do
    case decode(binary, opts) do
      {:ok, payload} -> payload
      {:error, %Arrow.DecodeError{} = e} -> raise e
    end
  end

  ## ---------------------------------------------------------------------
  ## Incremental decoding
  ## ---------------------------------------------------------------------

  @doc """
  Returns a fresh incremental decoder, see the module documentation.

  Options:

  - `:max_message_size` — the largest message (framing, metadata and
    body) the decoder will buffer, in bytes, or `:infinity`. A message
    that declares more is an `:unsupported` error as soon as its length
    is known, before its bytes are buffered. The same limit applies to a
    compressed body once decompressed. Default: 64 MiB.
  - `:validate` — the `Arrow.validate/2` level every batch and dictionary
    is checked at: `:basic` (default) or `:full`.
  - `:max_rows` — the largest number of rows a record batch, a dictionary
    or any array nested in them may declare, or `:infinity`. More is an
    `:unsupported` error, raised before the batch is decoded. The length
    of most arrays is bounded by the size of their buffers, but a `:null`
    column (or a struct without members) has none, so a message of a few
    bytes can declare 2^62 rows. Default: #{@default_max_rows}, the
    largest length every Arrow implementation must support; on a small
    device set it to what the application can afford to walk.
  - `:copy` — `true` copies every decoded buffer out of the message
    (`Arrow.Array.copy/1`), so that a batch does not keep the bytes of
    its whole message alive. Default: `false`.
  """
  @spec decoder([decode_option()]) :: decoder()
  def decoder(opts \\ []) do
    opts =
      opts
      |> Keyword.put_new(:max_message_size, @default_max_message_size)
      |> Body.decode_options!()

    %{
      schema: nil,
      dictionaries: %{},
      status: :open,
      pending: [],
      pending_size: 0,
      need: 4,
      max_message_size: opts[:max_message_size],
      body_opts: opts
    }
  end

  @doc """
  Feeds the next chunk of stream bytes to the decoder. Returns the events
  the chunk completed (possibly none) and the new decoder state, or the
  error that ends the stream. See the module documentation.
  """
  @spec feed(decoder(), binary()) ::
          {:ok, [event()], decoder()} | {:error, Arrow.DecodeError.t()}
  def feed(%{status: :open, pending_size: size, need: need} = decoder, chunk)
      when is_binary(chunk) do
    cond do
      size + byte_size(chunk) < need ->
        {:ok, [],
         %{decoder | pending: [decoder.pending, chunk], pending_size: size + byte_size(chunk)}}

      size == 0 ->
        run(chunk, decoder, [])

      true ->
        run(IO.iodata_to_binary([decoder.pending, chunk]), decoder, [])
    end
  end

  def feed(%{status: :done} = decoder, chunk) when is_binary(chunk), do: {:ok, [], decoder}
  def feed(%{status: {:failed, error}}, chunk) when is_binary(chunk), do: {:error, error}

  @doc """
  Tells the decoder its source is exhausted. Returns `:ok` when the stream
  ended at a message boundary after its Schema message (with or without
  an end-of-stream marker), and the error otherwise — including an error
  `feed/2` held back to deliver the events before it.
  """
  @spec finish(decoder()) :: :ok | {:error, Arrow.DecodeError.t()}
  def finish(%{status: {:failed, error}}), do: {:error, error}
  def finish(%{status: :open, schema: nil}), do: malformed("stream ended before Schema message")
  def finish(%{status: :open, pending_size: 0}), do: :ok
  def finish(%{status: :done}), do: :ok

  def finish(%{status: :open, pending_size: size, need: need}) do
    malformed(
      "truncated stream: it ends inside a message (#{size} bytes of at least #{need} present)"
    )
  end

  ## ---------------------------------------------------------------------
  ## Frame builders
  ## ---------------------------------------------------------------------

  @doc """
  Builds a single Schema message frame: continuation + length + padded
  metadata. No body. Returns iodata and the framing-inclusive metadata
  length (i.e. `8 + padded_metadata`), which is the size of the frame.
  """
  @spec schema_message_frame(Arrow.schema()) :: {iodata(), non_neg_integer()}
  def schema_message_frame(%{fields: _, metadata: _} = schema) do
    metadata = Metadata.encode_message({:Schema, Metadata.schema_to_fb(schema)}, 0)
    frame(metadata, [])
  end

  @doc """
  Builds a single RecordBatch message frame: continuation + length +
  padded metadata + body. Returns iodata, the framing-inclusive metadata
  length, and the body length; the frame is their sum in bytes.

  The iodata references the batch's buffers; nothing is copied. Raises
  `ArgumentError` when the batch does not pass `Arrow.validate/1`.
  """
  @spec record_batch_message_frame(Arrow.record_batch()) ::
          {iodata(), non_neg_integer(), non_neg_integer()}
  def record_batch_message_frame(%{schema: _, columns: _} = batch) do
    %{length: row_count, nodes: nodes, buffers: buffers, body: body, body_length: body_length} =
      Body.encode_to_iodata(batch)

    metadata =
      Metadata.encode_message(
        {:RecordBatch, %{length: row_count, nodes: nodes, buffers: buffers}},
        body_length
      )

    {iodata, meta_len} = frame(metadata, body)
    {iodata, meta_len, body_length}
  end

  @doc """
  Builds a single DictionaryBatch message frame from a dictionary id and
  its values array. Returns iodata + framing-inclusive metadata length +
  body length.

  With a `schema`, the values are validated against the field that uses
  dictionary `id` (and it is an `ArgumentError` for no field to use it);
  without one, against their own type.
  """
  @spec dictionary_batch_message_frame(non_neg_integer(), Arrow.Array.t(), Arrow.schema() | nil) ::
          {iodata(), non_neg_integer(), non_neg_integer()}
  def dictionary_batch_message_frame(id, array, schema \\ nil) when is_map(array) do
    %{nodes: nodes, buffers: buffers, body: body, body_length: body_length} =
      Body.encode_array_to_iodata(array, dictionary_value_field(schema, id))

    dict_batch_map = %{
      id: id,
      data: %{length: Arrow.Array.length(array), nodes: nodes, buffers: buffers},
      isDelta: false
    }

    metadata = Metadata.encode_message({:DictionaryBatch, dict_batch_map}, body_length)
    {iodata, meta_len} = frame(metadata, body)
    {iodata, meta_len, body_length}
  end

  @doc """
  End-of-stream marker: continuation marker followed by a zero length.
  """
  @spec eos() :: binary()
  def eos(), do: <<@continuation::little-32, 0::little-signed-32>>

  @doc """
  Validates the schema ↔ dictionaries registry pairing before encoding:
  every dictionary-encoded field in `schema` must have an entry for its
  id in `dictionaries`, or the output would reference a dictionary that
  is never written (spec-invalid). Raises `ArgumentError` otherwise.

  The converse direction (registry id with no referencing field) is
  checked where the DictionaryBatch messages are emitted.
  """
  @spec validate_dictionaries!(Arrow.schema(), dictionaries()) :: :ok
  def validate_dictionaries!(%{fields: _} = schema, dictionaries) when is_map(dictionaries) do
    Enum.each(dictionary_ids(schema), fn id ->
      Map.has_key?(dictionaries, id) ||
        raise(
          ArgumentError,
          "dictionary-encoded field references id #{id}, " <>
            "but the dictionaries registry has no entry for it"
        )
    end)
  end

  ## ---------------------------------------------------------------------
  ## Shared with Arrow.Ipc.File
  ## ---------------------------------------------------------------------

  @doc false
  # The ids of every dictionary the schema's fields use.
  @spec dictionary_ids(Arrow.schema()) :: [non_neg_integer()]
  def dictionary_ids(%{fields: fields}), do: fields |> collect_dictionary_ids([]) |> Enum.uniq()

  @doc false
  @spec check_batch_schema!(Arrow.record_batch(), Arrow.schema()) :: :ok
  def check_batch_schema!(%{schema: schema}, schema), do: :ok

  def check_batch_schema!(_batch, _schema) do
    raise ArgumentError,
          "cannot encode: a record batch has a different schema than the one being written"
  end

  @doc false
  # Decodes the RecordBatch of a message against `schema`. `opts` are
  # `t:Arrow.Ipc.Body.decode_opts/0`.
  @spec read_record_batch(Metadata.message(), binary(), Arrow.schema(), keyword()) ::
          Arrow.record_batch()
  def read_record_batch(%{header: {:RecordBatch, fb_batch}}, body, schema, opts) do
    {%{length: length, nodes: nodes, buffers: buffers}, body} = descriptors(fb_batch, body, opts)
    Body.decode(schema, length, nodes, buffers, body, opts)
  end

  def read_record_batch(%{header: other}, _body, _schema, _opts),
    do: malformed!("expected a RecordBatch message, found #{header_name(other)}")

  @doc false
  # Decodes the DictionaryBatch of a message into `{id, values}`.
  @spec read_dictionary_batch(Metadata.message(), binary(), Arrow.schema(), keyword()) ::
          {non_neg_integer(), Arrow.Array.t()}
  def read_dictionary_batch(%{header: {:DictionaryBatch, fb_dictionary}}, body, schema, opts) do
    if fb_dictionary.isDelta do
      unsupported!("delta DictionaryBatch is not yet supported")
    end

    id = fb_dictionary.id

    field =
      Arrow.find_by_dictionary_id(schema, id) ||
        malformed!("DictionaryBatch references unknown id #{inspect(id)}")

    {%{length: length, nodes: nodes, buffers: buffers}, body} =
      descriptors(fb_dictionary.data, body, opts)

    array = Body.decode_array_buffers(Arrow.value_field(field), nodes, buffers, body, opts)

    if Arrow.Array.length(array) != length do
      malformed!(
        "DictionaryBatch #{id} declares #{inspect(length)} values but its array has " <>
          "#{Arrow.Array.length(array)}"
      )
    end

    {id, array}
  end

  def read_dictionary_batch(%{header: other}, _body, _schema, _opts),
    do: malformed!("expected a DictionaryBatch message, found #{header_name(other)}")

  # The one place the descriptors of a RecordBatch (alone, or inside a
  # DictionaryBatch) are read, together with the body they describe: a
  # compressed body is replaced by its uncompressed form here, with the
  # buffer descriptors rewritten to match, so that everything downstream
  # only ever sees plain bodies.
  defp descriptors(fb_batch, body, opts) do
    %{buffers: buffers, compression: compression} =
      descriptors = Metadata.record_batch_descriptors(fb_batch)

    max_size = Keyword.get(opts, :max_message_size, :infinity)
    {buffers, body} = Compression.decompress_body(compression, buffers, body, max_size)
    {%{descriptors | buffers: buffers}, body}
  end

  defp header_name({variant, _}) when is_atom(variant), do: "#{variant}"
  defp header_name(_other), do: "no message header"

  ## ---------------------------------------------------------------------
  ## Encode internals
  ## ---------------------------------------------------------------------

  defp dictionary_value_field(nil, _id), do: nil

  defp dictionary_value_field(schema, id) do
    field =
      Arrow.find_by_dictionary_id(schema, id) ||
        raise ArgumentError, "dictionary id #{inspect(id)} has no referencing field in schema"

    Arrow.value_field(field)
  end

  defp collect_dictionary_ids(fields, acc) do
    Enum.reduce(fields, acc, fn %{dictionary: dict, children: children}, ids ->
      ids = if dict, do: [dict.id | ids], else: ids
      collect_dictionary_ids(children, ids)
    end)
  end

  # Returns {iodata, framing_inclusive_metadata_length}. The length includes
  # the 8-byte continuation+length prefix per the Block spec: callers writing
  # the Footer Block descriptors record this value directly.
  defp frame(metadata, body) do
    pad = rem(@alignment - rem(byte_size(metadata), @alignment), @alignment)
    len = byte_size(metadata) + pad
    prefix = <<@continuation::little-32, len::little-signed-32>>
    {[prefix, metadata, <<0::size(pad)-unit(8)>> | body], 8 + len}
  end

  ## ---------------------------------------------------------------------
  ## Decode internals
  ## ---------------------------------------------------------------------

  # Decodes messages off the front of `bin` until it runs out.
  defp run(bin, decoder, events) do
    case step(bin, decoder) do
      {:event, event, rest, decoder} ->
        run(rest, decoder, [event | events])

      {:more, need} ->
        {:ok, Enum.reverse(events), stash(decoder, bin, need)}

      :end_of_stream when decoder.schema == nil ->
        malformed("stream ended before Schema message")

      :end_of_stream ->
        {:ok, Enum.reverse([:end_of_stream | events]), release(decoder, :done)}

      {:error, error} when events == [] ->
        {:error, error}

      {:error, error} ->
        {:ok, Enum.reverse(events), release(decoder, {:failed, error})}
    end
  end

  defp stash(decoder, <<>>, _need), do: %{decoder | pending: [], pending_size: 0, need: 4}

  defp stash(decoder, bin, need) do
    # What is left over is a sub-binary of the chunk (or of the previous
    # message); do not let a few bytes keep all of it alive.
    bin =
      if :binary.referenced_byte_size(bin) > 2 * byte_size(bin), do: :binary.copy(bin), else: bin

    %{decoder | pending: [bin], pending_size: byte_size(bin), need: need}
  end

  defp release(decoder, status), do: %{decoder | status: status, pending: [], pending_size: 0}

  defp step(bin, decoder) do
    case split_message(bin, decoder.max_message_size) do
      {:message, message, body, rest} ->
        {event, decoder} = handle_message(message, body, decoder)
        {:event, event, rest, decoder}

      other ->
        other
    end
  rescue
    error in Arrow.DecodeError -> {:error, error}
  end

  # Standard framing: continuation marker, then the metadata length.
  defp split_message(<<@continuation::little-32, len::little-signed-32, rest::binary>>, max),
    do: split_metadata(len, 8, rest, max)

  defp split_message(<<@continuation::little-32, _::binary>>, _max), do: {:more, 8}

  # Legacy (pre-0.15) framing: the metadata length comes first.
  defp split_message(<<len::little-signed-32, rest::binary>>, max),
    do: split_metadata(len, 4, rest, max)

  defp split_message(_bin, _max), do: {:more, 4}

  defp split_metadata(0, _prefix, _rest, _max), do: :end_of_stream

  defp split_metadata(len, _prefix, _rest, _max) when len < 0,
    do: malformed!("negative message metadata length #{len}")

  defp split_metadata(len, prefix, rest, max) do
    check_message_size!(prefix + len, max)

    case rest do
      <<metadata::binary-size(^len), rest::binary>> ->
        split_body(metadata, prefix + len, rest, max)

      _ ->
        {:more, prefix + len}
    end
  end

  defp split_body(metadata, size, rest, max) do
    message = Metadata.decode_message(metadata)
    body_len = message.bodyLength

    if body_len < 0, do: malformed!("negative message body length #{body_len}")

    check_message_size!(size + body_len, max)

    case rest do
      <<body::binary-size(^body_len), rest::binary>> -> {:message, message, body, rest}
      _ -> {:more, size + body_len}
    end
  end

  defp check_message_size!(_size, :infinity), do: :ok
  defp check_message_size!(size, max) when size <= max, do: :ok

  defp check_message_size!(size, max) do
    unsupported!(
      "message of #{size} bytes exceeds the decoder's :max_message_size of #{max} bytes " <>
        "(the length is corrupt, or the limit needs raising)"
    )
  end

  defp handle_message(%{header: {:Schema, _}}, _body, %{schema: schema}) when schema != nil,
    do: malformed!("duplicate Schema message mid-stream")

  defp handle_message(%{header: {:Schema, fb_schema}}, _body, decoder) do
    schema = Metadata.schema_from_fb(fb_schema)
    {{:schema, schema}, %{decoder | schema: schema}}
  end

  defp handle_message(%{header: {kind, _}}, _body, _decoder)
       when kind in [:Tensor, :SparseTensor],
       do: unsupported!("#{kind} messages are out of scope for the stream reader")

  defp handle_message(%{header: {kind, _}}, _body, %{schema: nil})
       when kind in [:RecordBatch, :DictionaryBatch],
       do: malformed!("#{kind} message before Schema")

  defp handle_message(%{header: {:RecordBatch, _}} = message, body, decoder) do
    batch = read_record_batch(message, body, decoder.schema, body_opts(decoder))
    {{:record_batch, batch, decoder.dictionaries}, decoder}
  end

  defp handle_message(%{header: {:DictionaryBatch, _}} = message, body, decoder) do
    {id, array} = read_dictionary_batch(message, body, decoder.schema, body_opts(decoder))

    {{:dictionary, id, array},
     %{decoder | dictionaries: Map.put(decoder.dictionaries, id, array)}}
  end

  defp handle_message(%{header: other}, _body, _decoder),
    do: malformed!("unexpected Message header variant: #{header_name(other)}")

  defp body_opts(%{body_opts: opts, dictionaries: dictionaries}),
    do: [dictionaries: dictionaries] ++ opts

  # Folds the events of a whole stream into the payload of `decode/2`.
  defp collect([], payload), do: {:ok, %{payload | batches: Enum.reverse(payload.batches)}}
  defp collect([:end_of_stream | _], payload), do: collect([], payload)

  defp collect([{:schema, schema} | events], payload),
    do: collect(events, %{payload | schema: schema})

  defp collect([{:record_batch, batch, _dictionaries} | events], payload),
    do: collect(events, %{payload | batches: [batch | payload.batches]})

  defp collect([{:dictionary, id, array} | events], %{dictionaries: dictionaries} = payload) do
    case dictionaries do
      %{^id => previous} when previous != array and payload.batches != [] ->
        unsupported(
          "dictionary #{id} is replaced after record batches that use the previous one; " <>
            "decode/2 returns a single dictionary registry and cannot represent that. " <>
            "Read this stream with the incremental decoder (decoder/1, feed/2), whose " <>
            "record batch events carry the registry in effect for each batch"
        )

      _ ->
        collect(events, %{payload | dictionaries: Map.put(dictionaries, id, array)})
    end
  end

  defp malformed(message), do: {:error, %Arrow.DecodeError{kind: :malformed, message: message}}

  defp unsupported(message),
    do: {:error, %Arrow.DecodeError{kind: :unsupported, message: message}}

  @spec malformed!(String.t()) :: no_return()
  defp malformed!(message), do: raise(Arrow.DecodeError, kind: :malformed, message: message)

  @spec unsupported!(String.t()) :: no_return()
  defp unsupported!(message), do: raise(Arrow.DecodeError, kind: :unsupported, message: message)
end
