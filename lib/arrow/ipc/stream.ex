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
  framings, per message, as does the file reader (`Arrow.Ipc.File`). The
  encoders only write the current one.

  ## Stream composition

  A well-formed Arrow stream is:

      <Schema message>
      <DictionaryBatch message>   (zero or more)
      <RecordBatch message>       (zero or more)
      <EOS>

  DictionaryBatch messages may also appear between record batches. A
  later one for an id that already has a dictionary *replaces* it for the
  record batches that follow — or, when it is marked as a *delta*, adds
  its values to the end of that dictionary, which leaves the indices of
  the batches before it valid. A delta for an id that has no dictionary
  yet is `:malformed`.

  ## Whole streams

  `encode/4` and `decode/2` work on a complete stream held in memory.
  `encode_to_iodata/4` returns the same bytes as iodata that references
  the batches' own buffers — hand it to `:gen_tcp.send/2` or
  `File.write/2` as is; nothing is copied. `encode/4` flattens it, which
  is exactly one copy of the output. (With `:compression` the bodies are
  new, smaller binaries instead of references; see "Compression".)

  ### Dictionary replacement in `decode/2`

  `decode/2` returns one dictionary registry for the whole stream, and
  every column refers to its dictionary by the id of its field. When a
  stream replaces a dictionary after record batches have used it, the
  registry entry is therefore the old values followed by the new ones
  (`Arrow.Array.concat/1`), and the dictionary columns of the batches
  that follow the replacement — also those nested in struct, list and
  map columns — come back with their indices moved up by the number of
  old values. Null slots stay null. Each batch then reads the same
  against the one registry as it does from the incremental decoder
  against the registry of its event; only the indices differ from what
  is in the stream.

  A new dictionary that starts with the values of the one it replaces (a
  dictionary that grew, or was sent again) is used as it is, and nothing
  is renumbered. So is the result of a delta.

  Two streams cannot be represented this way and are an `:unsupported`
  error, to be read with the incremental decoder: one where an index,
  once moved up, no longer fits the index type of its field (an `int8`
  column whose dictionaries add up to more than 127 values), and one that
  replaces a dictionary which the values of *another* dictionary refer
  to.

  ## Lazy streams

  `stream!/2` turns any enumerable of binaries — `File.stream!/2`, a
  `Stream.resource/3` around a socket — into a lazy enumerable of the
  events described below, and `encode_stream/4` turns an enumerable of
  record batches into a lazy enumerable of frames. Both hold one message
  at a time:

      "in.arrows"
      |> File.stream!(65_536)
      |> Arrow.Ipc.Stream.stream!()
      |> Enum.each(fn
        {:record_batch, batch, dictionaries} -> ...
        _other -> :ok
      end)

      schema
      |> Arrow.Ipc.Stream.encode_stream(batches)
      |> Enum.into(File.stream!("out.arrows"))

  `stream!/2` raises `Arrow.DecodeError` where the functions below return
  it.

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
  - `{:dictionary, id, values}` — a dictionary was defined, replaced or
    extended by a delta. `values` is always the whole dictionary as it now
    stands (see "Delta dictionaries" below for what that costs).
  - `{:record_batch, batch, dictionaries}` — a record batch, together
    with the dictionary registry in effect *for that batch*. Resolve the
    batch's dictionary columns against this registry (for instance
    `Arrow.Array.to_list(column, dictionaries)`) and replacements are
    handled correctly without further bookkeeping. The registry of an
    event does not change when the stream goes on to replace or extend a
    dictionary.
  - `:end_of_stream` — the end-of-stream marker. Bytes fed afterwards are
    ignored.

  A chunk that ends inside a message yields no event for it; the decoder
  keeps the bytes and waits for more. It buffers the message in progress
  and nothing else, and the `:max_message_size` option bounds that: a
  message that declares itself larger is refused when its length is read,
  before its bytes are accepted. A message that arrives in several chunks
  is copied once, when it is complete; one that arrives within a single
  chunk is not copied at all. Chunks may be as small as the source makes
  them: until a message is complete, a chunk costs a constant amount of
  work, and the metadata of a message is parsed once.

  ### Delta dictionaries

  A delta is the exception to "nothing else". Every event carries a
  dictionary as one flat array, and the arrays handed out before must
  not change, so a dictionary that a delta extends is a new array: the
  old values and the new, joined (`Arrow.Array.concat/1`).

  That is done once per `feed/2` call and dictionary, however many
  deltas the chunk holds. The deltas of a call are joined to their
  dictionary together, when the call returns, and what the dictionary
  was after each of them — in its `{:dictionary, ...}` event and in the
  registry of the record batches that follow it — is a prefix of the
  result that shares its buffers. So the events of one call hold, beside
  the chunk, one array for each dictionary the chunk had deltas for
  (when the chunk also replaces the dictionary, one before and one
  after, of which only the first can be larger than the chunk), and the
  work of the call is linear in the size of those. Two things follow:

  - An earlier version of a dictionary keeps the buffers of the whole
    one alive, as any sub-binary does. It holds none of the later
    values: its buffers end where its values do, and an encoder writes
    only those. `Arrow.Array.copy/1` detaches it.
  - How a dictionary is laid out depends on how the stream was cut into
    chunks; what it says does not. Compare the events of two readings by
    value (`Arrow.Array.to_list/2`, `Arrow.Logical`), not as terms. A
    stream without deltas yields the same terms however it is cut.

  Across calls nothing is shared: every call that completes at least one
  delta copies its dictionary once. A stream of `d` deltas to a
  dictionary of `n` bytes costs `n` per call that completes one — `d *
  n` when it arrives a message at a time or in smaller pieces, as from a
  slow socket, though only one copy is alive at a time for a caller that
  lets go of the events. The time for that is quadratic in the length of
  such a stream, and nothing short of a dictionary in chunks would change
  it: with input from a peer that is not trusted, `:max_message_size`
  and `:max_rows` are what bound the size of a dictionary, and so the
  cost of a call. `decode/2`, which returns one registry for the whole
  stream, joins a dictionary and its deltas once.

  A delta whose values cannot be appended — the dictionary would outgrow
  `:max_rows` or 32-bit offsets, or nested values have offsets that
  point outside their child (which the `:basic` level of validation does
  not look for) — is an `:unsupported` error at that message, like any
  other error after the events before it.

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
  `:unsupported` error on older releases.

  Every encoder takes `compression: :lz4_frame | :zstd` and compresses
  the bodies it writes that way; `:compression_level` sets the ZSTD
  level. `:zstd` raises `ArgumentError` on an OTP release older than 28,
  where the option is given.

      Arrow.Ipc.Stream.encode(schema, batches, compression: :lz4_frame)
      Arrow.Ipc.Stream.writer(schema, dictionaries, compression: :zstd, compression_level: 3)

  Compression is decided per message. A body that does not get smaller —
  a batch of a few rows, data that is compressed already — is written
  plain, exactly as without the option, so a stream may mix compressed
  and plain messages (every reader handles that). Within a compressed
  body, a buffer that does not shrink is stored as it is. Compressing
  trades the encoder's "nothing is copied" for smaller output: the body
  is built anew, one buffer at a time, so the peak is the batch plus its
  compressed body.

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
  later replaces that dictionary for the batches that follow, or extends
  it when the frame is built with `delta: true`. Every frame is iodata;
  nothing is flattened.

  The frame builders check each frame on its own. A *writer* also checks
  that the frames make a stream — that every batch has the schema of the
  stream and that its dictionaries have been written:

      {head, writer} = Arrow.Ipc.Stream.writer(schema, dictionaries)
      {bytes, writer} = Arrow.Ipc.Stream.write_batch(writer, batch)
      {bytes, writer} = Arrow.Ipc.Stream.write_dictionary(writer, id, more, delta: true)
      {bytes, writer} = Arrow.Ipc.Stream.write_batch(writer, batch)
      tail = Arrow.Ipc.Stream.finish(writer)

  It holds no data, and has the same functions as the writer of
  `Arrow.Ipc.File`.

  ## Errors

  The decoders return `{:error, %Arrow.DecodeError{}}` with kind
  `:unsupported` (the input uses a feature this library does not read, or
  exceeds a limit of the decoder) or `:malformed` (the input is corrupt,
  truncated, or internally inconsistent); `Arrow.DecodeError` lists both.
  They do not raise for any input, the work of parsing metadata is bounded
  by its size, and everything they return has passed `Arrow.validate/2`.
  `decode!/2` and the enumerable of `stream!/2` raise the same error.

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

  @typedoc """
  An option of every encoder: the codec record batch and dictionary
  bodies are compressed with (`nil`, the default, for none) and the ZSTD
  compression level. See "Compression" in the module documentation.
  """
  @type encode_option ::
          {:compression, :lz4_frame | :zstd | nil}
          | {:compression_level, integer() | nil}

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

  @typedoc """
  The state of an incremental writer, see `writer/3`. It holds the
  schema, the options and the ids of the dictionaries written, and no
  data. Its keys are private.
  """
  @type writer :: %{optional(atom()) => term()}

  ## ---------------------------------------------------------------------
  ## Whole streams
  ## ---------------------------------------------------------------------

  @doc """
  Builds a complete Arrow IPC stream from a schema, zero or more record
  batches and the dictionaries registry, as iodata.

  The iodata references the buffers of `batches` and `dictionaries`
  directly; no buffer is copied.

  Options (`t:encode_option/0`): `:compression` and `:compression_level`,
  see "Compression" in the module documentation. A stream without
  dictionaries can be given the options as the third argument:
  `encode_to_iodata(schema, batches, compression: :lz4_frame)`.

  Raises `ArgumentError` when a batch has another schema than `schema`,
  when a batch or dictionary does not pass `Arrow.validate/2`, when the
  registry does not hold exactly the dictionary ids the schema uses, and
  for an option that is invalid or (`:zstd` before OTP 28) not available.
  """
  @spec encode_to_iodata(
          Arrow.schema(),
          [Arrow.record_batch()],
          dictionaries() | [encode_option()],
          [encode_option()]
        ) :: iodata()
  def encode_to_iodata(
        %{fields: _, metadata: _} = schema,
        batches,
        dictionaries \\ %{},
        opts \\ []
      )
      when is_list(batches) do
    {dictionaries, opts} = encode_args!(dictionaries, opts)

    [
      head_frames(schema, dictionaries, opts),
      Enum.map(batches, &batch_frame(&1, schema, opts)),
      eos()
    ]
  end

  @doc """
  The lazy form of `encode_to_iodata/4`: `batches` is any enumerable of
  record batches, and the result is a lazy enumerable of the stream's
  frames — the Schema message, one message per dictionary, one per batch,
  and the end-of-stream marker — each of them iodata.

  A batch is pulled from `batches` when its frame is asked for, so a
  stream of any length is written holding one batch at a time:

      schema
      |> Arrow.Ipc.Stream.encode_stream(batches)
      |> Enum.into(File.stream!("log.arrows"))

      schema
      |> Arrow.Ipc.Stream.encode_stream(batches)
      |> Enum.each(&:gen_tcp.send(socket, &1))

  The schema, the dictionaries and the options (those of
  `encode_to_iodata/4`, given the same way) are checked when this
  function is called, and it raises `ArgumentError` as
  `encode_to_iodata/4` does. Enumerating the result raises
  `ArgumentError` at a batch that has another schema or does not pass
  `Arrow.validate/2`; the frames before it have been produced by then.

  Every batch uses the dictionaries given here. To replace or extend a
  dictionary between batches, use a `writer/3`.
  """
  @spec encode_stream(
          Arrow.schema(),
          Enumerable.t(Arrow.record_batch()),
          dictionaries() | [encode_option()],
          [encode_option()]
        ) :: Enumerable.t(iodata())
  def encode_stream(%{fields: _, metadata: _} = schema, batches, dictionaries \\ %{}, opts \\ []) do
    {dictionaries, opts} = encode_args!(dictionaries, opts)

    Stream.concat([
      head_frames(schema, dictionaries, opts),
      Stream.map(batches, &batch_frame(&1, schema, opts)),
      [eos()]
    ])
  end

  # The Schema frame and one frame per dictionary, in id order. `opts`
  # have been through Body.encode_options!/1, here and below.
  defp head_frames(schema, dictionaries, opts) do
    validate_dictionaries!(schema, dictionaries)
    {schema_frame, _meta_len} = schema_message_frame(schema)

    dictionary_frames =
      for {id, array} <- Enum.sort_by(dictionaries, &elem(&1, 0)) do
        {frame, _meta_len, _body_len} = dictionary_frame(id, array, schema, false, opts)
        frame
      end

    [schema_frame | dictionary_frames]
  end

  defp batch_frame(batch, schema, opts) do
    check_batch_schema!(batch, schema)
    {frame, _meta_len, _body_len} = record_batch_frame(batch, opts)
    frame
  end

  @doc """
  Like `encode_to_iodata/4`, flattened into a binary. Without
  compression this is the only copy of the data the encoder makes.
  """
  @spec encode(
          Arrow.schema(),
          [Arrow.record_batch()],
          dictionaries() | [encode_option()],
          [encode_option()]
        ) :: binary()
  def encode(schema, batches, dictionaries \\ %{}, opts \\ []),
    do: IO.iodata_to_binary(encode_to_iodata(schema, batches, dictionaries, opts))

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
  comes back with one registry that serves every batch; see "Dictionary
  replacement in `decode/2`" in the module documentation for how, and for
  the one case that is an `:unsupported` error.
  """
  @spec decode(binary(), [decode_option()]) ::
          {:ok, payload()} | {:error, Arrow.DecodeError.t()}
  def decode(binary, opts \\ []) when is_binary(binary) do
    # A delta is not joined to its dictionary as it is read, as the
    # incremental decoder has to: the pieces are collected and joined
    # once, at the end.
    decoder = %{decoder(Keyword.put_new(opts, :max_message_size, :infinity)) | join_deltas: false}

    with {:ok, events, decoder} <- feed_events(decoder, binary),
         :ok <- finish(decoder) do
      # What the search for a dictionary that only grew may cost, in
      # slots compared: see prefix?/4.
      budget = 8 * byte_size(binary) + 1024
      max_rows = decoder.body_opts[:max_rows]

      collect(events, %{
        schema: nil,
        dictionaries: %{},
        batches: [],
        budget: budget,
        max_rows: max_rows
      })
    end
  rescue
    error in Arrow.DecodeError -> {:error, error}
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
      message: nil,
      join_deltas: true,
      joins: %{},
      open: %{},
      joined: %{},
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
  def feed(decoder, chunk) when is_binary(chunk), do: feed_events(decoder, chunk)

  # feed/2, and for decode/2 — whose decoder does not join deltas — also
  # `{:delta, id, new_values}` events.
  @spec feed_events(decoder(), binary()) ::
          {:ok, [event() | {:delta, non_neg_integer(), Arrow.Array.t()}], decoder()}
          | {:error, Arrow.DecodeError.t()}
  defp feed_events(%{status: :open, pending_size: size, need: need} = decoder, chunk) do
    cond do
      size + byte_size(chunk) < need ->
        {:ok, [],
         %{decoder | pending: [decoder.pending, chunk], pending_size: size + byte_size(chunk)}}

      size == 0 ->
        run(chunk, decoder, [], decoder.dictionaries)

      true ->
        run(IO.iodata_to_binary([decoder.pending, chunk]), decoder, [], decoder.dictionaries)
    end
  rescue
    # Not expected: what can keep the deltas of this call from being
    # joined has been checked as each of them arrived.
    error in Arrow.DecodeError -> {:error, error}
  end

  defp feed_events(%{status: :done} = decoder, _chunk), do: {:ok, [], decoder}
  defp feed_events(%{status: {:failed, error}}, _chunk), do: {:error, error}

  @doc """
  Tells the decoder its source is exhausted. Returns `:ok` when the stream
  ended at a message boundary after its Schema message (with or without
  an end-of-stream marker), and the error otherwise — including an error
  `feed/2` held back to deliver the events before it.

  Given a `writer/3` instead, ends the stream being written: returns its
  last bytes, the end-of-stream marker (`eos/0`), mirroring
  `Arrow.Ipc.File.finish/1`. The two are told apart by their keys, which
  never coincide: what `decoder/1` returns is always taken for a decoder
  and what `writer/3` returns for a writer.
  """
  @spec finish(decoder()) :: :ok | {:error, Arrow.DecodeError.t()}
  @spec finish(writer()) :: iodata()
  def finish(%{missing: _, written: written}) when is_list(written), do: eos()
  def finish(%{status: {:failed, error}}), do: {:error, error}
  def finish(%{status: :open, schema: nil}), do: malformed("stream ended before Schema message")
  def finish(%{status: :open, pending_size: 0}), do: :ok
  def finish(%{status: :done}), do: :ok

  def finish(%{status: :open, pending_size: size, need: need}) do
    malformed(
      "truncated stream: it ends inside a message (#{size} bytes of at least #{need} present)"
    )
  end

  @doc """
  Decodes a stream lazily from any enumerable of binaries — its bytes in
  chunks of any size — into a lazy enumerable of the events of `feed/2`:

      "log.arrows"
      |> File.stream!(65_536)
      |> Arrow.Ipc.Stream.stream!()
      |> Enum.each(fn
        {:schema, schema} -> ...
        {:dictionary, id, values} -> ...
        {:record_batch, batch, dictionaries} -> ...
        :end_of_stream -> ...
      end)

  The source can be a `File.stream!/2`, a `Stream.resource/3` that reads a
  socket or a UART, or a list of binaries. Chunks are pulled from it as
  events are asked for, and only the message in progress is buffered, so
  memory use does not grow with the length of the stream. Nothing is
  pulled once the end-of-stream marker has been read, which matters for a
  source that would block waiting for more.

  To get only the batches, each with the dictionary registry in effect
  for it:

      for {:record_batch, batch, dictionaries} <- Enum.to_list(events), do: ...

      Stream.flat_map(events, fn
        {:record_batch, batch, dictionaries} -> [{batch, dictionaries}]
        _other -> []
      end)

  Takes the options of `decoder/1`; invalid ones raise `ArgumentError`
  here, not when the result is enumerated.

  Like `File.stream!/2`, and unlike the other decoders, the enumerable
  **raises**: an `Arrow.DecodeError` when the stream is malformed,
  unsupported, or ends inside a message or before its Schema message. The
  events that precede the error in the stream are yielded first.
  """
  @spec stream!(Enumerable.t(binary()), [decode_option()]) :: Enumerable.t(event())
  def stream!(chunks, opts \\ []) do
    decoder = decoder(opts)

    chunks
    |> Stream.transform(
      fn -> decoder end,
      fn chunk, decoder ->
        case feed(decoder, chunk) do
          # The end-of-stream marker, or an error after the events of
          # this chunk: the stream is ended below, before another chunk
          # is asked for (the source may block, or never end).
          {:ok, events, %{status: :done} = decoder} ->
            {events ++ [:"$stop"], decoder}

          {:ok, events, %{status: {:failed, error}} = decoder} ->
            {events ++ [{:"$raise", error}], decoder}

          {:ok, events, decoder} ->
            {events, decoder}

          {:error, error} ->
            raise error
        end
      end,
      fn decoder ->
        case finish(decoder) do
          :ok -> {[], decoder}
          {:error, error} -> raise error
        end
      end,
      fn _decoder -> :ok end
    )
    |> Stream.transform(nil, fn
      :"$stop", acc -> {:halt, acc}
      {:"$raise", error}, _acc -> raise error
      event, acc -> {[event], acc}
    end)
  end

  ## ---------------------------------------------------------------------
  ## Incremental writing
  ## ---------------------------------------------------------------------

  @doc """
  Starts an Arrow IPC stream. Returns its first bytes — the Schema
  message and one message for each of the given `dictionaries` — and a
  writer for the rest:

      {head, writer} = Arrow.Ipc.Stream.writer(schema, dictionaries)
      {bytes, writer} = Arrow.Ipc.Stream.write_batch(writer, batch)
      ...
      tail = Arrow.Ipc.Stream.finish(writer)

  Each call returns iodata to send or append, in order, and the new
  writer. This is `Arrow.Ipc.File.writer/3` for streams: the same four
  functions, with the same checks. Unlike a file, a stream may replace a
  dictionary between batches, see `write_dictionary/4`.

  The options are those of `encode_to_iodata/4`, given the same way
  (`writer(schema, compression: :lz4_frame)` when there are no
  dictionaries to start with). They apply to every dictionary and batch
  written through the writer.

  The frame builders (`schema_message_frame/1` and the others) produce
  the same bytes without any of the checks.

  Raises `ArgumentError` when a dictionary does not pass
  `Arrow.validate/2` or no field of the schema uses its id, and for an
  invalid option.
  """
  @spec writer(Arrow.schema(), dictionaries() | [encode_option()], [encode_option()]) ::
          {iodata(), writer()}
  def writer(%{fields: _, metadata: _} = schema, dictionaries \\ %{}, opts \\ []) do
    {dictionaries, opts} = encode_args!(dictionaries, opts)
    {schema_frame, _size} = schema_message_frame(schema)
    writer = %{schema: schema, missing: dictionary_ids(schema), written: [], opts: opts}

    {frames, writer} =
      dictionaries
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.map_reduce(writer, fn {id, values}, writer ->
        write_dictionary(writer, id, values)
      end)

    {[schema_frame | frames], writer}
  end

  @doc """
  Writes dictionary `id`. Returns the bytes to write and the new writer.

  Writing an id again *replaces* that dictionary for the batches that
  follow; the batches already written keep the one they were written
  with. With `delta: true`, `values` holds only new entries, which
  readers append to the dictionary they have: the indices of earlier
  batches stay valid, and later batches may use the new entries.

  Raises `ArgumentError` when the values do not pass `Arrow.validate/2`
  against the field that uses the dictionary, when no field does, and for
  a delta to a dictionary that has not been written.
  """
  @spec write_dictionary(writer(), non_neg_integer(), Arrow.Array.t(), delta: boolean()) ::
          {iodata(), writer()}
  def write_dictionary(%{schema: schema, written: written} = writer, id, values, opts \\ []) do
    delta? = delta_option!(opts)

    if delta? and id not in written do
      raise ArgumentError,
            "cannot write a delta for dictionary #{id}: the dictionary has not been written"
    end

    {frame, _meta_len, _body_len} = dictionary_frame(id, values, schema, delta?, writer.opts)

    {frame,
     %{writer | missing: List.delete(writer.missing, id), written: Enum.uniq([id | written])}}
  end

  @doc """
  Writes a record batch. Returns the bytes to write and the writer.

  Raises `ArgumentError` when the batch has another schema than the
  stream, when it does not pass `Arrow.validate/1`, or when a dictionary
  of the schema has not been written yet.
  """
  @spec write_batch(writer(), Arrow.record_batch()) :: {iodata(), writer()}
  def write_batch(%{schema: schema, missing: missing} = writer, batch) do
    check_dictionaries_written!(missing)
    {batch_frame(batch, schema, writer.opts), writer}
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

  Without compression the iodata references the batch's buffers and
  nothing is copied. Options (`t:encode_option/0`): `:compression` and
  `:compression_level`; the body length returned is that of the body as
  written.

  Raises `ArgumentError` when the batch does not pass `Arrow.validate/1`,
  and for an invalid option.
  """
  @spec record_batch_message_frame(Arrow.record_batch(), [encode_option()]) ::
          {iodata(), non_neg_integer(), non_neg_integer()}
  def record_batch_message_frame(%{schema: _, columns: _} = batch, opts \\ []),
    do: record_batch_frame(batch, Body.encode_options!(opts))

  @doc false
  # record_batch_message_frame/2 with its options checked already.
  @spec record_batch_frame(Arrow.record_batch(), Body.encode_opts()) ::
          {iodata(), non_neg_integer(), non_neg_integer()}
  def record_batch_frame(batch, opts) do
    %{body: body, body_length: body_length} = encoded = Body.encode_to_iodata(batch, opts)
    metadata = Metadata.encode_message({:RecordBatch, fb_record_batch(encoded)}, body_length)
    {iodata, meta_len} = frame(metadata, body)
    {iodata, meta_len, body_length}
  end

  # The RecordBatch table of an encoded body. A plain body has no
  # `compression` key at all, which keeps its metadata as it always was.
  defp fb_record_batch(%{length: length, nodes: nodes, buffers: buffers, compression: nil}),
    do: %{length: length, nodes: nodes, buffers: buffers}

  defp fb_record_batch(%{length: length, nodes: nodes, buffers: buffers, compression: c}),
    do: %{length: length, nodes: nodes, buffers: buffers, compression: c}

  @doc """
  Builds a single DictionaryBatch message frame from a dictionary id and
  its values array. Returns iodata + framing-inclusive metadata length +
  body length.

  With a `schema`, the values are validated against the field that uses
  dictionary `id` (and it is an `ArgumentError` for no field to use it);
  without one, against their own type.

  Options:

  - `:delta` — `true` marks the message as a *delta*: `array` holds only
    new entries, which a reader appends to the dictionary it has for
    `id`. Default: `false`, the message defines or replaces the
    dictionary.
  - `:compression`, `:compression_level` — see `t:encode_option/0`.
  """
  @spec dictionary_batch_message_frame(
          non_neg_integer(),
          Arrow.Array.t(),
          Arrow.schema() | nil,
          [{:delta, boolean()} | encode_option()]
        ) ::
          {iodata(), non_neg_integer(), non_neg_integer()}
  def dictionary_batch_message_frame(id, array, schema \\ nil, opts \\ []) when is_map(array) do
    {delta, opts} = Keyword.pop(opts, :delta, false)
    dictionary_frame(id, array, schema, delta_option!(delta: delta), Body.encode_options!(opts))
  end

  @doc false
  # dictionary_batch_message_frame/4 with its options checked already.
  @spec dictionary_frame(
          non_neg_integer(),
          Arrow.Array.t(),
          Arrow.schema() | nil,
          boolean(),
          Body.encode_opts()
        ) :: {iodata(), non_neg_integer(), non_neg_integer()}
  def dictionary_frame(id, array, schema, delta?, opts) do
    %{body: body, body_length: body_length} =
      encoded = Body.encode_array_to_iodata(array, dictionary_value_field(schema, id), opts)

    dict_batch_map = %{
      id: id,
      data: fb_record_batch(Map.put(encoded, :length, Arrow.Array.length(array))),
      isDelta: delta?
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
  # The dictionaries and options of an encoder that takes
  # `(dictionaries \\ %{}, opts \\ [])`, where the options may stand in
  # the place of the dictionaries. The options come back checked.
  @spec encode_args!(term(), term()) :: {dictionaries(), Body.encode_opts()}
  def encode_args!(dictionaries, opts) when is_map(dictionaries) and is_list(opts),
    do: {dictionaries, Body.encode_options!(opts)}

  def encode_args!(opts, []) when is_list(opts), do: {%{}, Body.encode_options!(opts)}

  def encode_args!(dictionaries, opts) do
    raise ArgumentError,
          "expected a dictionary registry (a map) and a list of options, got " <>
            "#{inspect(dictionaries, limit: 5)} and #{inspect(opts, limit: 5)}"
  end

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
  @spec check_dictionaries_written!([non_neg_integer()]) :: :ok
  def check_dictionaries_written!([]), do: :ok

  def check_dictionaries_written!([id | _]) do
    raise ArgumentError,
          "dictionary-encoded field references id #{id}, but that dictionary " <>
            "has not been written"
  end

  @doc false
  @spec delta_option!(keyword()) :: boolean()
  def delta_option!(opts) do
    case Keyword.validate!(opts, delta: false)[:delta] do
      delta? when is_boolean(delta?) -> delta?
      other -> raise ArgumentError, ":delta must be a boolean, got #{inspect(other)}"
    end
  end

  @doc false
  # Decodes the DictionaryBatch of a message into `{id, values, delta?}`.
  # The values of a delta are the new entries only, see
  # `concat_dictionary/3`.
  @spec read_dictionary_batch(Metadata.message(), binary(), Arrow.schema(), keyword()) ::
          {non_neg_integer(), Arrow.Array.t(), boolean()}
  def read_dictionary_batch(%{header: {:DictionaryBatch, fb_dictionary}}, body, schema, opts) do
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

    {id, array, fb_dictionary.isDelta == true}
  end

  def read_dictionary_batch(%{header: other}, _body, _schema, _opts),
    do: malformed!("expected a DictionaryBatch message, found #{header_name(other)}")

  @doc false
  # The dictionary `id` made of `pieces` — a dictionary and the deltas
  # after it, or the dictionaries decode/2 joins — as one array. `opts`
  # are `t:Arrow.Ipc.Body.decode_opts/0`; the joined length is held to
  # `:max_rows` like that of any array.
  @spec concat_dictionary(non_neg_integer(), [Arrow.Array.t(), ...], keyword()) ::
          Arrow.Array.t()
  def concat_dictionary(_id, [array], _opts), do: array

  def concat_dictionary(id, pieces, opts) do
    check_rows!(id, Enum.reduce(pieces, 0, &(Arrow.Array.length(&1) + &2)), opts)
    Arrow.Array.concat(pieces)
  rescue
    # Offsets that outgrow 32 bits: the parts are valid, their sum is not
    # an array of this type.
    error in ArgumentError ->
      unsupported!("dictionary #{id} cannot be extended: #{error.message}")
  end

  defp check_rows!(id, length, opts) do
    case Keyword.get(opts, :max_rows, @default_max_rows) do
      max when is_integer(max) and length > max ->
        unsupported!(
          "dictionary #{id} grows to #{length} values, which exceeds the decoder's " <>
            ":max_rows of #{max}"
        )

      _ ->
        length
    end
  end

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
  #
  # A message that is not complete yet costs nothing but the buffering:
  # `need` says how many bytes there must be before it is worth looking
  # again, so feed/2 only collects chunks until then (in a list, flattened
  # once), and the metadata, once parsed, is kept in `:message` so that it
  # is not parsed again when the body has arrived.
  #
  # `events` are those of this call so far, latest first, and `registry`
  # is the dictionary registry the call started with: see settle/3.
  defp run(bin, decoder, events, registry) do
    case step(bin, decoder) do
      {:event, event, rest, decoder} ->
        run(rest, decoder, [event | events], registry)

      {:more, need, message} ->
        {events, decoder} = settle(events, decoder, registry)
        {:ok, events, stash(%{decoder | message: message}, bin, need)}

      :end_of_stream when decoder.schema == nil ->
        malformed("stream ended before Schema message")

      :end_of_stream ->
        {events, decoder} = settle([:end_of_stream | events], decoder, registry)
        {:ok, events, release(decoder, :done)}

      {:error, error} when events == [] ->
        {:error, error}

      {:error, error} ->
        {events, decoder} = settle(events, decoder, registry)
        {:ok, events, release(decoder, {:failed, error})}
    end
  end

  # The events of one call in stream order, and the decoder as it is
  # between calls.
  #
  # A call that read no delta is done: this is all that a stream without
  # deltas ever costs.
  defp settle(events, %{joins: joins} = decoder, _registry) when map_size(joins) == 0,
    do: {Enum.reverse(events), decoder}

  # A delta is not joined to its dictionary when it is read (see
  # defer_delta/4): a chunk of many deltas would make as many copies of
  # the dictionary, all of them alive in the events of the call. Each
  # dictionary that deltas were read for is joined here, once, and the
  # states it went through on the way — the dictionary as of every
  # `{:dictionary, ...}` event and in the registry of every record batch
  # in between — are prefixes of that one array, which share its buffers.
  #
  # The events are then replayed from `registry`, the registry the call
  # started with, with every stand-in replaced by the array it stands
  # for. What the replay ends with is the registry of the decoder.
  defp settle(events, %{joins: joins, open: open} = decoder, registry) do
    versions =
      Map.new(joins, fn {key, %{id: id, base: base, pieces: pieces, lengths: lengths}} ->
        whole = concat_dictionary(id, [base | Enum.reverse(pieces)], max_rows: :infinity)
        # An empty delta leaves the length as it was.
        lengths = lengths |> Enum.reverse() |> Enum.dedup()
        {key, Map.new(Enum.zip(lengths, Arrow.Array.prefixes(whole, lengths)))}
      end)

    {events, registry} =
      events
      |> Enum.reverse()
      |> Enum.map_reduce(registry, fn
        {:dictionary, id, %{join: key, length: length}}, registry ->
          values = versions |> Map.fetch!(key) |> Map.fetch!(length)
          {{:dictionary, id, values}, Map.put(registry, id, values)}

        {:dictionary, id, values} = event, registry ->
          {event, Map.put(registry, id, values)}

        {:record_batch, batch, _stand_ins}, registry ->
          {{:record_batch, batch, registry}, registry}

        event, registry ->
          {event, registry}
      end)

    joined = for {id, key} <- open, into: decoder.joined, do: {id, Map.fetch!(joins, key).spans}
    {events, %{decoder | dictionaries: registry, joins: %{}, open: %{}, joined: joined}}
  end

  defp stash(decoder, <<>>, _need), do: %{decoder | pending: [], pending_size: 0, need: 4}

  defp stash(decoder, bin, need) do
    # What is left over is a sub-binary of the chunk (or of the previous
    # message); do not let a few bytes keep all of it alive.
    bin =
      if :binary.referenced_byte_size(bin) > 2 * byte_size(bin), do: :binary.copy(bin), else: bin

    %{decoder | pending: [bin], pending_size: byte_size(bin), need: need}
  end

  defp release(decoder, status),
    do: %{decoder | status: status, pending: [], pending_size: 0, message: nil}

  defp step(bin, %{message: nil} = decoder) do
    case split_message(bin, decoder.max_message_size) do
      {:metadata, message, size} -> take_body(bin, message, size, decoder)
      other -> other
    end
  rescue
    error in Arrow.DecodeError -> {:error, error}
  end

  # The metadata of the message at the front of `bin` was parsed by an
  # earlier step.
  defp step(bin, %{message: {message, size}} = decoder) do
    take_body(bin, message, size, %{decoder | message: nil})
  rescue
    error in Arrow.DecodeError -> {:error, error}
  end

  # `size` is that of the message's prefix and metadata.
  defp take_body(bin, %{bodyLength: body_len} = message, size, decoder) do
    case bin do
      <<_::binary-size(^size), body::binary-size(^body_len), rest::binary>> ->
        {event, decoder} = handle_message(message, body, decoder)
        {:event, event, rest, decoder}

      _ ->
        {:more, size + body_len, {message, size}}
    end
  end

  # Standard framing: continuation marker, then the metadata length.
  defp split_message(<<@continuation::little-32, len::little-signed-32, rest::binary>>, max),
    do: split_metadata(len, 8, rest, max)

  defp split_message(<<@continuation::little-32, _::binary>>, _max), do: {:more, 8, nil}

  # Legacy (pre-0.15) framing: the metadata length comes first.
  defp split_message(<<len::little-signed-32, rest::binary>>, max),
    do: split_metadata(len, 4, rest, max)

  defp split_message(_bin, _max), do: {:more, 4, nil}

  defp split_metadata(0, _prefix, _rest, _max), do: :end_of_stream

  defp split_metadata(len, _prefix, _rest, _max) when len < 0,
    do: malformed!("negative message metadata length #{len}")

  defp split_metadata(len, prefix, rest, max) do
    check_message_size!(prefix + len, max)

    case rest do
      <<metadata::binary-size(^len), _rest::binary>> ->
        message = Metadata.decode_message(metadata)
        body_len = message.bodyLength

        if body_len < 0, do: malformed!("negative message body length #{body_len}")

        check_message_size!(prefix + len + body_len, max)
        {:metadata, message, prefix + len}

      _ ->
        {:more, prefix + len, nil}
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

  defp handle_message(%{header: {kind, _}}, _body, %{schema: nil})
       when kind in [:RecordBatch, :DictionaryBatch],
       do: malformed!("#{kind} message before Schema")

  defp handle_message(%{header: {:RecordBatch, _}} = message, body, decoder) do
    batch = read_record_batch(message, body, decoder.schema, body_opts(decoder))
    {{:record_batch, batch, decoder.dictionaries}, decoder}
  end

  defp handle_message(%{header: {:DictionaryBatch, _}} = message, body, decoder) do
    opts = body_opts(decoder)
    {id, values, delta?} = read_dictionary_batch(message, body, decoder.schema, opts)

    case decoder do
      %{join_deltas: true} when delta? ->
        defer_delta(decoder, id, values, opts)

      %{join_deltas: true, dictionaries: dictionaries} ->
        decoder = %{end_join(decoder, id) | dictionaries: Map.put(dictionaries, id, values)}
        {{:dictionary, id, values}, decoder}

      # For decode/2, which joins the pieces itself (see collect/2). All
      # this decoder needs of a dictionary is its length, to check the
      # indices of the batches against at the :full level; a null array
      # of that length stands in for it in the registry.
      %{join_deltas: false, dictionaries: dictionaries} ->
        length = Arrow.Array.length(values)

        {tag, length} =
          case dictionaries do
            _dictionaries when not delta? -> {:dictionary, length}
            %{^id => previous} -> {:delta, check_rows!(id, previous.length + length, opts)}
            _dictionaries -> no_dictionary_for_delta!(id)
          end

        {{tag, id, values},
         %{decoder | dictionaries: Map.put(dictionaries, id, Arrow.Array.null(length))}}
    end
  end

  defp handle_message(%{header: other}, _body, _decoder),
    do: malformed!("unexpected Message header variant: #{header_name(other)}")

  # A dictionary that is defined anew is no longer one that deltas of
  # this call extend, nor one this decoder has joined.
  defp end_join(%{open: open, joined: joined} = decoder, id)
       when is_map_key(open, id) or is_map_key(joined, id),
       do: %{decoder | open: Map.delete(open, id), joined: Map.delete(joined, id)}

  defp end_join(decoder, _id), do: decoder

  # A delta for dictionary `id`, held back until the end of the call
  # (see settle/3). In `:joins`, under a key of its own, is what will be
  # joined then: the dictionary the first delta of the call found, the
  # deltas since, and the length after each of them. `:open` has the key
  # of the join each dictionary id is in, until the dictionary is
  # replaced.
  #
  # Until then a stand-in is what the event and the registry hold: a null
  # array of the length the dictionary now has — which is all the decoder
  # needs of a dictionary, to check the indices of the batches against at
  # the :full level — marked with the key of its join.
  #
  # Everything that can keep the pieces from being joined is checked
  # here, so that the error is that of this message: the length the
  # dictionary grows to, offsets that would outgrow 32 bits (`:spans`
  # adds them up), and offsets that lead nowhere, which the :basic level
  # of validation lets through inside nested values (see joinable!/3).
  defp defer_delta(
         %{dictionaries: dictionaries, joins: joins, open: open} = decoder,
         id,
         values,
         opts
       ) do
    join =
      case {open, dictionaries} do
        {%{^id => key}, _dictionaries} ->
          Map.fetch!(joins, key)

        {_open, %{^id => base}} ->
          length = Arrow.Array.length(base)

          join = %{
            key: map_size(joins),
            id: id,
            base: base,
            pieces: [],
            lengths: [],
            length: length
          }

          case decoder.joined do
            %{^id => spans} -> Map.put(join, :spans, spans)
            _ -> Map.put(join, :spans, nil)
          end

        _ ->
          no_dictionary_for_delta!(id)
      end

    length = check_rows!(id, join.length + Arrow.Array.length(values), opts)

    join =
      case join do
        %{spans: nil, base: base} ->
          base = joinable!(id, base, opts)
          %{join | base: base, spans: spans(base, 0, Arrow.Array.length(base))}

        join ->
          join
      end

    piece = joinable!(id, values, opts)
    spans = add_spans!(id, join.spans, spans(piece, 0, Arrow.Array.length(piece)))

    join = %{
      join
      | pieces: [piece | join.pieces],
        lengths: [length | join.lengths],
        length: length,
        spans: spans
    }

    stand_in = Map.put(Arrow.Array.null(length), :join, join.key)

    {{:dictionary, id, stand_in},
     %{
       decoder
       | dictionaries: Map.put(dictionaries, id, stand_in),
         joins: Map.put(joins, join.key, join),
         open: Map.put(open, id, join.key)
     }}
  end

  # The array as Arrow.Array.concat/1 can take it for a piece: one whose
  # offsets, at every depth, stay within what they refer to.
  #
  # The first and last offset of every array have been validated, which
  # is all that joining an array without children reads. Joining nested
  # arrays also follows the offsets in between, into the children — and
  # only the :full level has checked those. A nested array is therefore
  # compacted (Arrow.Array.copy/1, which follows the same offsets, and
  # raises where they leave their child), after which each array in it is
  # exactly what its parent refers to, and validated again. With `copy:
  # true` the body decoder has done both.
  defp joinable!(id, %{type: type} = array, opts) do
    if Arrow.Type.layout(type) in [:list, :fixed_size_list, :struct] and opts[:copy] != true do
      compact = Arrow.Array.copy(array)

      case Arrow.validate(compact) do
        :ok -> compact
        {:error, reason} -> unsupported!("dictionary #{id} cannot be extended: #{reason}")
      end
    else
      array
    end
  rescue
    error in ArgumentError ->
      unsupported!("dictionary #{id} cannot be extended: #{error.message}")
  end

  # What slots `from..from + count - 1` of the array, and of the arrays
  # below it, add to each 32-bit offsets buffer of a concatenation: the
  # number of bytes, or of child slots, they span. In the order of the
  # array tree, as Arrow.Array.concat/1 walks it.
  defp spans(%{dictionary_id: _}, _from, _count), do: []

  defp spans(%{type: type} = array, from, count) do
    case Arrow.physical(type) do
      {:variable_binary, 4} ->
        {_first, span} = offset_span(array, :int32, from, count)
        [span]

      {:list, width} ->
        kind = if width == 4, do: :int32, else: :int64
        {first, span} = offset_span(array, kind, from, count)
        below = spans(array.values, first, span)
        if width == 4, do: [span | below], else: below

      {:fixed_size_list, size} ->
        spans(array.values, from * size, count * size)

      {:struct, nil} ->
        Enum.flat_map(array.children, &spans(&1, from, count))

      _other ->
        []
    end
  end

  defp offset_span(_array, _kind, _from, 0), do: {0, 0}

  defp offset_span(%{offsets: offsets}, kind, from, count) do
    first = Arrow.Buffer.primitive_at(offsets, kind, from)
    {first, Arrow.Buffer.primitive_at(offsets, kind, from + count) - first}
  end

  defp add_spans!(id, spans, added) do
    Enum.zip_with(spans, added, fn span, more ->
      if span + more > 0x7FFFFFFF do
        unsupported!(
          "dictionary #{id} cannot be extended: offsets up to #{span + more} do not fit " <>
            "32 bits; use the large_ variant of the type"
        )
      end

      span + more
    end)
  end

  @spec no_dictionary_for_delta!(term()) :: no_return()
  defp no_dictionary_for_delta!(id),
    do: malformed!("delta DictionaryBatch for id #{id}, which has no dictionary to extend")

  defp body_opts(%{body_opts: opts, dictionaries: dictionaries}),
    do: [dictionaries: dictionaries] ++ opts

  # Folds the events of a whole stream into the payload of `decode/2`.
  # The events come from a decoder that does not join deltas: a delta is
  # a `{:delta, id, new_values}` event.
  #
  # While folding, `dictionaries` maps an id to `{generations, shift}`:
  # the dictionaries the stream has had for the id that record batches
  # have used, latest first, and the number of values in all but the
  # latest — which is where the latest starts in their concatenation, and
  # what the indices of the batches that use it are shifted by. A
  # generation is the list of its pieces, a dictionary and the deltas to
  # it, latest first. Everything is joined once, at the end.
  defp collect([], %{schema: schema, dictionaries: dictionaries, batches: batches} = payload) do
    dictionaries =
      Map.new(dictionaries, fn {id, {generations, _shift}} ->
        pieces = generations |> Enum.concat() |> Enum.reverse()
        {id, concat_dictionary(id, pieces, max_rows: payload.max_rows)}
      end)

    {:ok, %{schema: schema, dictionaries: dictionaries, batches: Enum.reverse(batches)}}
  end

  defp collect([:end_of_stream | _], payload), do: collect([], payload)

  defp collect([{:schema, schema} | events], payload),
    do: collect(events, %{payload | schema: schema})

  defp collect([{:record_batch, batch, _dictionaries} | events], payload) do
    shifts =
      for {id, {_generations, shift}} when shift > 0 <- payload.dictionaries,
          into: %{},
          do: {id, shift}

    batch =
      if shifts == %{},
        do: batch,
        else: %{batch | columns: Enum.map(batch.columns, &shift_array(&1, shifts))}

    collect(events, %{payload | batches: [batch | payload.batches]})
  end

  # The decoder has checked that there is a dictionary to extend.
  defp collect([{:delta, id, values} | events], %{dictionaries: dictionaries} = payload) do
    %{^id => {[latest | earlier], shift}} = dictionaries
    entry = {[[values | latest] | earlier], shift}
    collect(events, %{payload | dictionaries: Map.put(dictionaries, id, entry)})
  end

  defp collect([{:dictionary, id, array} | events], payload) do
    %{schema: schema, dictionaries: dictionaries, batches: batches, budget: budget} = payload

    {entry, budget} =
      case dictionaries do
        %{^id => {[latest | earlier], shift}} when batches != [] ->
          case prefix?(latest, array, Arrow.find_by_dictionary_id(schema, id), budget) do
            {true, budget} ->
              {{[[array] | earlier], shift}, budget}

            {false, latest, budget} ->
              check_shiftable!(schema, id)
              {{[[array], latest | earlier], shift + pieces_length(latest)}, budget}
          end

        _ ->
          {{[[array]], 0}, budget}
      end

    collect(events, %{payload | dictionaries: Map.put(dictionaries, id, entry), budget: budget})
  end

  defp pieces_length(pieces), do: Enum.reduce(pieces, 0, &(Arrow.Array.length(&1) + &2))

  # Whether the dictionary `new` starts with the values of `old`, in which
  # case every index into `old` means the same in `new` — a dictionary
  # that was sent again, or one that grew (which is also what a delta
  # looks like from here).
  #
  # Compared as values, a chunk at a time, stopping at the first
  # difference. The slots compared are charged to `budget`, which is
  # proportional to the size of the stream: most arrays cannot be longer
  # than their buffers allow, but some have none (a null array, a struct
  # without members), and a few bytes of those can declare billions of
  # rows. When the budget does not cover a comparison the answer is no,
  # which is always safe: the dictionaries are then joined.
  #
  # `old` is the pieces of a dictionary, latest first. They are joined
  # only when it comes to comparing values, and then stay joined: `{false,
  # pieces, budget}` returns them as they now are. A piece is thus joined
  # once on behalf of a dictionary that is at least as long as the join.
  defp prefix?(old, new, field, budget) do
    old_length = pieces_length(old)

    cond do
      old == [new] ->
        {true, budget}

      Arrow.Array.length(new) < old_length ->
        {false, old, budget}

      # Dictionary columns inside the values compare by what they refer
      # to, which is not known here.
      field == nil or collect_dictionary_ids(field.children, []) != [] ->
        {false, old, budget}

      old_length > budget ->
        {false, old, budget}

      true ->
        joined = concat_dictionary(field.dictionary.id, Enum.reverse(old), max_rows: :infinity)

        if prefix_values?(joined, new, old_length),
          do: {true, budget - old_length},
          else: {false, [joined], budget - old_length}
    end
  end

  defp prefix_values?(old, new, length) do
    prefix_chunks?(old, new, 0, length)
  rescue
    # Values that passed the :basic level of validation may still not be
    # readable (offsets that run backwards, say). Not a dictionary that
    # grew, then.
    ArgumentError -> false
  end

  defp prefix_chunks?(_old, _new, length, length), do: true

  defp prefix_chunks?(old, new, offset, length) do
    count = min(1024, length - offset)

    Arrow.Array.to_list(Arrow.Array.slice(old, offset, count)) ==
      Arrow.Array.to_list(Arrow.Array.slice(new, offset, count)) and
      prefix_chunks?(old, new, offset + count, length)
  end

  # A dictionary whose field lies inside the values of another dictionary
  # is referred to by that dictionary's values, not by record batches,
  # and those are not renumbered.
  defp check_shiftable!(%{fields: fields}, id) do
    if id in inner_dictionary_ids(fields, []) do
      unsupported!(
        "dictionary #{id}, which the values of another dictionary refer to, is replaced " <>
          "after record batches that use the previous one; decode/2 cannot represent " <>
          "that in a single registry. " <> incremental_hint()
      )
    end
  end

  defp inner_dictionary_ids(fields, acc) do
    Enum.reduce(fields, acc, fn
      %{dictionary: nil, children: children}, acc -> inner_dictionary_ids(children, acc)
      %{children: children}, acc -> collect_dictionary_ids(children, acc)
    end)
  end

  defp incremental_hint() do
    "Read this stream with the incremental decoder (decoder/1 and feed/2, or stream!/2), " <>
      "whose record batch events carry the registry in effect for each batch"
  end

  # Adds the shift of its dictionary to the indices of every dictionary
  # column in the array, at any depth.
  defp shift_array(%{dictionary_id: id, indices: indices} = column, shifts) do
    case shifts do
      %{^id => shift} -> %{column | indices: shift_indices(indices, shift, id)}
      _ -> column
    end
  end

  defp shift_array(%{values: %{} = child} = array, shifts),
    do: %{array | values: shift_array(child, shifts)}

  defp shift_array(%{children: children} = array, shifts),
    do: %{array | children: Enum.map(children, &shift_array(&1, shifts))}

  defp shift_array(array, _shifts), do: array

  defp shift_indices(%{length: 0} = indices, _shift, _id), do: indices

  defp shift_indices(%{type: %{bit_width: bits, signed: signed} = type} = indices, shift, id) do
    %{length: n, null_count: null_count, validity: validity, values: values} = indices
    max = Bitwise.bsl(1, if(signed, do: bits - 1, else: bits)) - 1
    validity = if null_count == 0, do: nil, else: validity
    slots = binary_part(values, 0, n * div(bits, 8))
    %{indices | values: shift_slots(slots, bits, validity, 0, {shift, max, type, id}, <<>>)}
  end

  # Slots are read unsigned. One above `max` is a negative index, which is
  # invalid and stays that; a null slot is left as it is.
  defp shift_slots(<<>>, _bits, _validity, _slot, _spec, acc), do: acc

  defp shift_slots(slots, bits, validity, slot, {shift, max, type, id} = spec, acc) do
    <<index::little-size(^bits), rest::binary>> = slots

    index =
      cond do
        index > max ->
          index

        validity != nil and not Arrow.Buffer.valid?(validity, slot) ->
          index

        index + shift > max ->
          unsupported!(
            "dictionary #{id} is replaced after record batches that use the previous one; " <>
              "decode/2 returns a single dictionary registry, in which the new values " <>
              "follow the old ones, and index #{index} moved up by #{shift} does not fit " <>
              "the index type #{inspect(type)}. " <> incremental_hint()
          )

        true ->
          index + shift
      end

    shift_slots(rest, bits, validity, slot + 1, spec, <<acc::binary, index::little-size(bits)>>)
  end

  defp malformed(message), do: {:error, %Arrow.DecodeError{kind: :malformed, message: message}}

  @spec malformed!(String.t()) :: no_return()
  defp malformed!(message), do: raise(Arrow.DecodeError, kind: :malformed, message: message)

  @spec unsupported!(String.t()) :: no_return()
  defp unsupported!(message), do: raise(Arrow.DecodeError, kind: :unsupported, message: message)
end
