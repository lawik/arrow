# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.Ipc.File do
  @moduledoc """
  Encodes and decodes the Arrow IPC **file** format.

  The file format wraps the streaming format with magic bytes and a
  Footer FlatBuffers table that supports random access — consumers can
  jump straight to the footer and read individual record batches by
  offset, without scanning the whole stream linearly.

  ## On-disk layout

      "ARROW1\\0\\0"          (8 bytes magic prefix)
      <schema message>        (stream-format framing)
      <dictionary messages>
      <batch 0 message>
      <batch 1 message>
      ...
      <EOS>                   (continuation + zero length; 8 bytes)
      <Footer FlatBuffer>     (variable; contains schema + Block descriptors)
      <footer length>         (4 bytes, i32 little-endian)
      "ARROW1"                (6 bytes magic suffix)

  Each `Block` in the Footer is `{offset, metaDataLength, bodyLength}`,
  pointing at one record batch or dictionary message within the file:

  - `offset` — absolute byte offset where the message's continuation
    marker starts.
  - `metaDataLength` — the framing-inclusive metadata size:
    `8 + padded_metadata_bytes`. Per the upstream spec the recorded
    value *includes* the 8-byte prefix.
  - `bodyLength` — the raw body byte count after the metadata.

  ## Whole files

  `encode/4` and `decode/2` work on a complete file held in memory.
  `encode_to_iodata/4` returns the same bytes as iodata that references
  the batches' own buffers, for `File.write/2`; `encode/4` flattens it,
  which is exactly one copy of the output.

  ## Random access

  A *reader* reads the footer and then only the messages asked for. It
  works over a file on disk without loading it, over a binary, or over
  anything that can serve byte ranges:

      {:ok, reader} = Arrow.Ipc.File.open("log.arrow")
      reader.schema
      Arrow.Ipc.File.batch_count(reader)
      {:ok, dictionaries} = Arrow.Ipc.File.read_dictionaries(reader)
      {:ok, batch} = Arrow.Ipc.File.read_batch(reader, 3)
      :ok = Arrow.Ipc.File.close(reader)

  `open/2` opens the file itself (and `close/1` closes it). `reader/2`
  takes the source from the caller:

  - a binary holding the file;
  - an IO device opened by `:file.open/2` or `File.open/2` in `:binary`
    mode, read with `:file.pread/3`;
  - `{read, size}`, where `size` is the size of the file in bytes and
    `read` is a function `(offset, length -> {:ok, binary} | :eof |
    {:error, reason})` that returns `length` bytes at `offset`.

  Opening reads the two magics and the footer. `read_batch/2` reads one
  message — its metadata and body in a single read of exactly the size
  the footer records — and nothing else. `stream!/1` is a lazy enumerable
  of all the batches that reads each one as it is asked for.

  Over a binary source nothing is copied: the batch's buffers are
  sub-binaries of the source, and keep the whole file binary alive for as
  long as any of them is referenced. Pass `copy: true` (or use
  `Arrow.Array.copy/1`) when a batch outlives the binary. Over a file on
  disk each batch references only the bytes of its own message.

  ## Writing incrementally

  A *writer* produces the file piece by piece, so that batches can be
  appended to a file as they come into being without any of them being
  kept:

      {head, writer} = Arrow.Ipc.File.writer(schema, dictionaries)
      {bytes, writer} = Arrow.Ipc.File.write_batch(writer, batch)
      ...
      tail = Arrow.Ipc.File.finish(writer)

  Each call returns iodata to append to the output, in order, and the new
  writer; the writer itself holds no data, only the schema and one
  footer entry (three integers) per message written. Dictionaries can be
  given up front or written with `write_dictionary/4`, as long as every
  dictionary of the schema is written before the first batch. A
  dictionary can be extended later, between batches, with a delta
  (`delta: true`). `Arrow.Ipc.Stream.writer/3` has the same functions.

  A file whose writer never reached `finish/1` (power was lost, say) has
  no footer and cannot be opened as a file. Its contents are not lost:
  everything after the 8-byte magic is a valid IPC stream, which
  `Arrow.Ipc.Stream`'s incremental decoder reads up to the last complete
  batch.

  ## Notes

  - Dictionaries are written as DictionaryBatch messages before the
    record batches, with Block descriptors recorded in the Footer's
    `dictionaries` list; they are read back through those Blocks. The
    file format has no dictionary replacement: a second dictionary for an
    id is rejected on both sides.
  - It does have *delta* dictionaries, which add values to the end of a
    dictionary and may sit anywhere among the record batches. The readers
    apply every delta of the file before any batch is read, so there is
    one registry for the whole file: each dictionary with all its deltas
    (`Arrow.Array.concat/1`). A delta for an id without a dictionary is
    `:malformed`, as are dictionary Blocks that overlap one another (a
    Block that is listed twice is read once) and record batch Blocks that
    overlap or repeat: what a file makes a reader do is bounded by its
    size.
  - The Schema appears once in the inline stream prefix and again in
    the Footer. Reading uses *only* the Footer's copy — the inline
    stream prefix is never parsed — and does not cross-check the two.
  - Messages in the legacy (pre-0.15) framing, without a continuation
    marker, are read like the current ones, as in `Arrow.Ipc.Stream`.
    The writers only write the current framing.
  - Compressed bodies (`LZ4_FRAME`, `ZSTD`) are decompressed on reading,
    and written with the `:compression` option of the encoders and the
    writer, both as in `Arrow.Ipc.Stream` (see "Compression" there). The
    footer records every body at the length it has in the file, so
    random access works the same on a compressed file: `read_batch/2`
    reads and decompresses one message.

  ## Errors

  The readers return `{:error, %Arrow.DecodeError{}}` with kind
  `:unsupported` (the input uses a feature this library does not read, or
  exceeds a limit of the reader) or `:malformed` (the input is corrupt,
  truncated, or internally inconsistent), and `{:error, {:io, reason}}`
  when the source cannot be read. Everything they return has passed
  `Arrow.validate/2`. `decode!/2` raises the `Arrow.DecodeError`.

  The encoders and the writer raise `ArgumentError` for a batch or
  dictionary that does not pass `Arrow.validate/2`.
  """

  alias Arrow.Ipc.{Body, Metadata, Stream}

  @magic "ARROW1\0\0"
  @magic_suffix "ARROW1"
  @continuation 0xFFFFFFFF
  # The magic suffix and the footer length before it.
  @trailer_size 10

  @typedoc "Dictionary registry: dictionary id → values array."
  @type dictionaries :: %{optional(non_neg_integer()) => Arrow.Array.t()}

  @typedoc "Everything a decoded file carries: schema, dictionary registry, batches."
  @type payload :: %{
          schema: Arrow.schema(),
          dictionaries: dictionaries(),
          batches: [Arrow.record_batch()]
        }

  @typedoc """
  Serves byte ranges of a file: returns the `length` bytes at `offset`.
  """
  @type read_fun ::
          (offset :: non_neg_integer(), length :: non_neg_integer() ->
             {:ok, binary()} | :eof | {:error, term()})

  @typedoc "What a reader reads from, see the module documentation."
  @type source :: binary() | :file.io_device() | {read_fun(), size :: non_neg_integer()}

  @typedoc """
  A random-access reader. `:schema` is the file's schema; the other keys
  are private.
  """
  @type reader :: %{:schema => Arrow.schema(), optional(atom()) => term()}

  @typedoc "The state of an incremental writer. Its keys are private."
  @type writer :: %{optional(atom()) => term()}

  @typedoc "What reading can fail with."
  @type read_error :: Arrow.DecodeError.t() | {:io, term()}

  ## ---------------------------------------------------------------------
  ## Whole files
  ## ---------------------------------------------------------------------

  @doc """
  Encodes a schema, zero or more record batches and the dictionaries
  registry into a complete Arrow IPC file, as iodata that references the
  buffers of `batches` and `dictionaries` directly.

  Takes the options of `Arrow.Ipc.Stream.encode_to_iodata/4`
  (`:compression`, `:compression_level`), also in the place of the
  dictionaries when there are none, and raises `ArgumentError` under the
  same conditions.
  """
  @spec encode_to_iodata(
          Arrow.schema(),
          [Arrow.record_batch()],
          dictionaries() | [Stream.encode_option()],
          [Stream.encode_option()]
        ) :: iodata()
  def encode_to_iodata(
        %{fields: _, metadata: _} = schema,
        batches,
        dictionaries \\ %{},
        opts \\ []
      )
      when is_list(batches) do
    {dictionaries, opts} = Stream.encode_args!(dictionaries, opts)
    Stream.validate_dictionaries!(schema, dictionaries)
    {head, writer} = writer(schema, dictionaries, opts)
    {frames, writer} = Enum.map_reduce(batches, writer, &write_batch(&2, &1))
    [head, frames, finish(writer)]
  end

  @doc """
  Like `encode_to_iodata/4`, flattened into a binary. Without
  compression this is the only copy of the data the encoder makes.
  """
  @spec encode(
          Arrow.schema(),
          [Arrow.record_batch()],
          dictionaries() | [Stream.encode_option()],
          [Stream.encode_option()]
        ) :: binary()
  def encode(schema, batches, dictionaries \\ %{}, opts \\ []),
    do: IO.iodata_to_binary(encode_to_iodata(schema, batches, dictionaries, opts))

  @doc """
  Parses an Arrow IPC file binary into `{:ok, %{schema:, dictionaries:,
  batches:}}` or `{:error, %Arrow.DecodeError{}}`.

  The buffers of the decoded arrays are sub-binaries of `binary` unless
  `:copy` is set: as long as any of them is referenced, all of `binary`
  stays in memory. To read only some batches, or a file that is not in
  memory, use a reader.

  Takes the options of `reader/2`.
  """
  @spec decode(binary(), [Stream.decode_option()]) ::
          {:ok, payload()} | {:error, Arrow.DecodeError.t()}
  def decode(binary, opts \\ []) when is_binary(binary) do
    with {:ok, reader} <- reader(binary, opts),
         {:ok, dictionaries} <- read_dictionaries(reader),
         {:ok, batches} <- read_batches(reader, dictionaries) do
      {:ok, %{schema: reader.schema, dictionaries: dictionaries, batches: batches}}
    end
  end

  @doc """
  Like `decode/2`, but returns the payload directly and raises
  `Arrow.DecodeError` on failure.
  """
  @spec decode!(binary(), [Stream.decode_option()]) :: payload()
  def decode!(binary, opts \\ []) when is_binary(binary) do
    case decode(binary, opts) do
      {:ok, payload} -> payload
      {:error, %Arrow.DecodeError{} = e} -> raise e
    end
  end

  ## ---------------------------------------------------------------------
  ## Random access
  ## ---------------------------------------------------------------------

  @doc """
  Opens the Arrow IPC file at `path` for random access and reads its
  footer. Takes the options of `reader/2`. Close the reader with
  `close/1`.
  """
  @spec open(Path.t(), [Stream.decode_option()]) :: {:ok, reader()} | {:error, read_error()}
  def open(path, opts \\ []) do
    case :file.open(path, [:read, :raw, :binary]) do
      {:ok, device} ->
        case reader(device, opts) do
          {:ok, reader} ->
            {:ok, Map.put(reader, :device, device)}

          {:error, _} = error ->
            :file.close(device)
            error
        end

      {:error, reason} ->
        {:error, {:io, reason}}
    end
  end

  @doc """
  Closes the file of a reader returned by `open/2`. Does nothing to a
  reader built by `reader/2`, whose source belongs to the caller.
  """
  @spec close(reader()) :: :ok
  def close(%{device: device}) do
    _ = :file.close(device)
    :ok
  end

  def close(%{schema: _}), do: :ok

  @doc """
  Builds a random-access reader over `source` (see the module
  documentation) and reads the file's footer through it.

  Options:

  - `:validate` — the `Arrow.validate/2` level every batch and dictionary
    read through this reader is checked at: `:basic` (default) or `:full`
    (which reads the dictionaries for every batch that has dictionary
    columns, to check the indices).
  - `:max_rows` — the largest number of rows a record batch, a dictionary
    or any array nested in them may declare, or `:infinity`; see
    `Arrow.Ipc.Stream.decoder/1`. Default: 2^31 - 1.
  - `:max_message_size` — the largest message (metadata and body, as
    stored and once decompressed) the reader will read, in bytes, or
    `:infinity` (default: no message can be larger than the file, but a
    compressed body can expand to many times its size).
  - `:copy` — `true` copies every decoded buffer (`Arrow.Array.copy/1`).
    It makes no difference over a file on disk, where every read is a
    binary of its own already; over a binary source it keeps a batch from
    holding on to the whole file. Default: `false`.
  """
  @spec reader(source(), [Stream.decode_option()]) :: {:ok, reader()} | {:error, read_error()}
  def reader(source, opts \\ []) do
    opts = Body.decode_options!(opts)

    with {:ok, read, size} <- source(source) do
      guard(fn -> read_footer(%{read: read, size: size, opts: opts}) end)
    end
  end

  @doc """
  The number of record batches in the file.
  """
  @spec batch_count(reader()) :: non_neg_integer()
  def batch_count(%{batch_count: count}), do: count

  @doc """
  The number of rows of record batch `index` (zero-based), reading only
  the batch's metadata and not its body.
  """
  @spec batch_length(reader(), non_neg_integer()) ::
          {:ok, non_neg_integer()} | {:error, read_error()}
  def batch_length(%{batches: blocks} = reader, index) when is_integer(index) and index >= 0 do
    guard(fn ->
      block = fetch_block!(blocks, index)

      case read_block(reader, %{block | bodyLength: 0}) do
        {%{header: {:RecordBatch, %{length: length}}}, _body}
        when is_integer(length) and length >= 0 ->
          {:ok, length}

        _other ->
          malformed!("file Block #{index} does not point at a valid RecordBatch message")
      end
    end)
  end

  @doc """
  Reads and decodes record batch `index` (zero-based), and only that
  batch. Dictionary columns hold indices; resolve them with the registry
  from `read_dictionaries/1`.
  """
  @spec read_batch(reader(), non_neg_integer()) ::
          {:ok, Arrow.record_batch()} | {:error, read_error()}
  def read_batch(%{batches: blocks} = reader, index) when is_integer(index) and index >= 0 do
    guard(fn -> {:ok, read_batch!(reader, fetch_block!(blocks, index), nil)} end)
  end

  @doc """
  Reads and decodes every dictionary of the file into a registry
  (`%{id => values_array}`).
  """
  @spec read_dictionaries(reader()) :: {:ok, dictionaries()} | {:error, read_error()}
  def read_dictionaries(%{dictionaries: _} = reader) do
    guard(fn -> {:ok, read_all_dictionaries(reader)} end)
  end

  @doc """
  A lazy enumerable of the record batches of the file, in order. Each
  batch is read (one message, in one read) when it is asked for, so a
  file of any size is walked holding one batch at a time:

      {:ok, reader} = Arrow.Ipc.File.open("log.arrow")
      {:ok, dictionaries} = Arrow.Ipc.File.read_dictionaries(reader)

      reader
      |> Arrow.Ipc.File.stream!()
      |> Enum.each(fn batch -> ... end)

      :ok = Arrow.Ipc.File.close(reader)

  The reader must stay open while the result is enumerated. Dictionary
  columns hold indices; resolve them with the registry from
  `read_dictionaries/1`, which is the same for every batch of a file.

  Like `File.stream!/2`, the enumerable **raises** where `read_batch/2`
  returns an error: the `Arrow.DecodeError`, or a `RuntimeError` when the
  source cannot be read. The batches before the failing one are yielded
  first.
  """
  @spec stream!(reader()) :: Enumerable.t(Arrow.record_batch())
  def stream!(%{batches: blocks} = reader) do
    Elixir.Stream.transform(
      blocks,
      fn -> raising(fn -> validation_dictionaries(reader) end) end,
      fn block, dictionaries ->
        {[raising(fn -> read_batch!(reader, block, dictionaries) end)], dictionaries}
      end,
      fn _dictionaries -> :ok end
    )
  end

  # The :full level checks dictionary indices: the registry is read once
  # for the whole enumeration rather than for every batch.
  defp validation_dictionaries(%{opts: opts} = reader) do
    if opts[:validate] == :full, do: read_all_dictionaries(reader), else: %{}
  end

  defp raising(fun) do
    fun.()
  catch
    {:io, reason} -> raise "cannot read the Arrow IPC file: #{inspect(reason)}"
  end

  ## ---------------------------------------------------------------------
  ## Writing incrementally
  ## ---------------------------------------------------------------------

  @doc """
  Starts an Arrow IPC file. Returns the first bytes of the file — the
  magic, the schema and the given `dictionaries` — and a writer for the
  rest.

  The options are those of `Arrow.Ipc.Stream.encode_to_iodata/4`
  (`:compression`, `:compression_level`), given the same way; they apply
  to every dictionary and batch written through the writer.

  Raises `ArgumentError` when a dictionary does not pass
  `Arrow.validate/2` or no field of the schema uses its id, and for an
  invalid option.
  """
  @spec writer(Arrow.schema(), dictionaries() | [Stream.encode_option()], [
          Stream.encode_option()
        ]) :: {iodata(), writer()}
  def writer(%{fields: _, metadata: _} = schema, dictionaries \\ %{}, opts \\ []) do
    {dictionaries, opts} = Stream.encode_args!(dictionaries, opts)
    {schema_frame, schema_size} = Stream.schema_message_frame(schema)

    writer = %{
      schema: schema,
      opts: opts,
      offset: byte_size(@magic) + schema_size,
      dictionaries: [],
      batches: [],
      missing: Stream.dictionary_ids(schema),
      written: %{}
    }

    {frames, writer} =
      dictionaries
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.map_reduce(writer, fn {id, values}, writer ->
        write_dictionary(writer, id, values)
      end)

    {[@magic, schema_frame, frames], writer}
  end

  @doc """
  Appends dictionary `id` to the file. Returns the bytes to write and the
  new writer.

  With `delta: true`, `values` holds only new entries for a dictionary
  that has been written already; readers append them to it. A delta may
  be written at any point, also between batches: a reader of the file
  puts the dictionary together before it reads any batch, and since a
  delta only adds entries, the indices of every batch stay valid.

  Raises `ArgumentError` when the values do not pass `Arrow.validate/2`
  against the field that uses the dictionary, when no field does, when
  the dictionary has been written already and this is not a delta (the
  file format has no dictionary replacement), or for a delta to a
  dictionary that has not been written.
  """
  @spec write_dictionary(writer(), non_neg_integer(), Arrow.Array.t(), delta: boolean()) ::
          {iodata(), writer()}
  def write_dictionary(%{schema: schema, written: written} = writer, id, values, opts \\ []) do
    delta? = Stream.delta_option!(opts)

    case {delta?, is_map_key(written, id)} do
      {false, true} ->
        raise ArgumentError,
              "dictionary #{id} has already been written; the Arrow file format does not " <>
                "allow replacing a dictionary (it can be extended: pass delta: true)"

      {true, false} ->
        raise ArgumentError,
              "cannot write a delta for dictionary #{id}: the dictionary has not been written"

      _ ->
        :ok
    end

    {frame, meta_len, body_len} = Stream.dictionary_frame(id, values, schema, delta?, writer.opts)

    block = %{offset: writer.offset, metaDataLength: meta_len, bodyLength: body_len}

    {frame,
     %{
       writer
       | offset: writer.offset + meta_len + body_len,
         dictionaries: [block | writer.dictionaries],
         missing: List.delete(writer.missing, id),
         written: Map.put(written, id, true)
     }}
  end

  @doc """
  Appends a record batch to the file. Returns the bytes to write and the
  new writer.

  Raises `ArgumentError` when the batch has another schema than the
  file, when it does not pass `Arrow.validate/1`, or when a dictionary of
  the schema has not been written yet.
  """
  @spec write_batch(writer(), Arrow.record_batch()) :: {iodata(), writer()}
  def write_batch(%{schema: schema, missing: missing} = writer, batch) do
    Stream.check_dictionaries_written!(missing)
    Stream.check_batch_schema!(batch, schema)
    {frame, meta_len, body_len} = Stream.record_batch_frame(batch, writer.opts)
    block = %{offset: writer.offset, metaDataLength: meta_len, bodyLength: body_len}

    {frame,
     %{writer | offset: writer.offset + meta_len + body_len, batches: [block | writer.batches]}}
  end

  @doc """
  Ends the file. Returns its last bytes: the end-of-stream marker, the
  footer and the closing magic.
  """
  @spec finish(writer()) :: iodata()
  def finish(%{schema: schema, dictionaries: dictionaries, batches: batches}) do
    footer = Metadata.encode_footer(schema, Enum.reverse(dictionaries), Enum.reverse(batches))
    [Stream.eos(), footer, <<byte_size(footer)::little-signed-32>>, @magic_suffix]
  end

  ## ---------------------------------------------------------------------
  ## Read internals
  ## ---------------------------------------------------------------------

  # Everything below signals failure by raising Arrow.DecodeError or
  # throwing {:io, reason}; the public functions turn that into a result.
  defp guard(fun) do
    fun.()
  rescue
    error in Arrow.DecodeError -> {:error, error}
  catch
    {:io, _reason} = error -> {:error, error}
  end

  defp source(binary) when is_binary(binary) do
    {:ok, fn offset, length -> {:ok, binary_part(binary, offset, length)} end, byte_size(binary)}
  end

  defp source({read, size}) when is_function(read, 2) and is_integer(size) and size >= 0,
    do: {:ok, read, size}

  defp source(device) when is_pid(device) or elem(device, 0) == :file_descriptor do
    case :file.position(device, :eof) do
      {:ok, size} -> {:ok, &:file.pread(device, &1, &2), size}
      {:error, reason} -> {:error, {:io, reason}}
    end
  end

  defp source(other) do
    raise ArgumentError,
          "expected a binary, an IO device or a {read_fun, size} tuple, got #{inspect(other, limit: 5)}"
  end

  # Reads exactly `length` bytes at `offset`, which the caller has checked
  # to lie within the file.
  defp pread!(_reader, _offset, 0), do: <<>>

  defp pread!(%{read: read}, offset, length) do
    case read.(offset, length) do
      {:ok, bytes} when byte_size(bytes) == length -> bytes
      {:ok, bytes} when is_binary(bytes) -> short_read!(offset, length)
      :eof -> short_read!(offset, length)
      {:error, reason} -> throw({:io, reason})
      other -> throw({:io, {:unexpected_read_result, other}})
    end
  end

  @spec short_read!(non_neg_integer(), non_neg_integer()) :: no_return()
  defp short_read!(offset, length),
    do: malformed!("the file ended while reading #{length} bytes at offset #{offset}")

  defp read_footer(%{size: size} = reader) do
    if size < byte_size(@magic) + @trailer_size do
      malformed!("too small to be an Arrow IPC file (#{size} bytes)")
    end

    if pread!(reader, 0, byte_size(@magic)) != @magic do
      malformed!("not an Arrow IPC file: it does not start with the ARROW1 magic")
    end

    footer_end = size - @trailer_size

    footer_length =
      case pread!(reader, footer_end, @trailer_size) do
        <<footer_length::little-signed-32, @magic_suffix>> -> footer_length
        _ -> malformed!("not a complete Arrow IPC file: it does not end with the ARROW1 magic")
      end

    if footer_length <= 0 or footer_length > footer_end - byte_size(@magic) do
      malformed!("footer length #{footer_length} does not fit the #{size}-byte file")
    end

    footer_start = footer_end - footer_length
    footer = pread!(reader, footer_start, footer_length)

    %{schema: schema, dictionaries: dictionaries, batches: batches} =
      Metadata.decode_footer(footer)

    # A footer Block costs 24 bytes and may point at a message of any
    # size. Batches that share bytes would let a small file ask for any
    # amount of work, most of all when the shared message is compressed.
    check_disjoint!(sorted_blocks(batches), 0, "record batch")

    {:ok,
     Map.merge(reader, %{
       schema: schema,
       data_end: footer_start,
       dictionaries: dictionaries,
       batches: batches,
       batch_count: length(batches)
     })}
  end

  defp fetch_block!(blocks, index) do
    case Enum.fetch(blocks, index) do
      {:ok, block} ->
        block

      :error ->
        malformed!("record batch #{index} is out of range: the file has #{length(blocks)}")
    end
  end

  # Reads the message a footer Block points at: its parsed metadata and
  # its body, in one read. The Block is untrusted; it is checked to lie
  # between the leading magic and the footer before anything is read, so
  # a read is never larger than the file.
  defp read_block(reader, %{offset: offset, metaDataLength: meta_len, bodyLength: body_len}) do
    if not block_within?(offset, meta_len, body_len, reader.data_end) do
      malformed!(
        "file Block (offset #{inspect(offset)}, metadata length #{inspect(meta_len)}, body " <>
          "length #{inspect(body_len)}) does not lie within the file's data"
      )
    end

    check_message_size!(meta_len + body_len, reader.opts[:max_message_size])

    # The Block's metadata length covers the prefix: the continuation
    # marker and the length, or in the legacy (pre-0.15) framing the
    # length alone. Either way the metadata is what follows the prefix
    # (its padding included), and the body what follows the metadata.
    case pread!(reader, offset, meta_len + body_len) do
      <<@continuation::little-32, len::little-signed-32, rest::binary>>
      when len > 0 and len <= meta_len - 8 ->
        split_block(rest, meta_len - 8)

      <<len::little-signed-32, rest::binary>> when len > 0 and len <= meta_len - 4 ->
        split_block(rest, meta_len - 4)

      _ ->
        malformed!(
          "Block at offset #{offset} does not point at a message whose metadata fits " <>
            "the #{meta_len} bytes the Block declares"
        )
    end
  end

  defp check_message_size!(size, max) when is_integer(max) and size > max do
    unsupported!(
      "message of #{size} bytes exceeds the reader's :max_message_size of #{max} bytes"
    )
  end

  defp check_message_size!(_size, _max), do: :ok

  defp split_block(bytes, metadata_size) do
    <<metadata::binary-size(^metadata_size), body::binary>> = bytes
    {Metadata.decode_message(metadata), body}
  end

  defp block_within?(offset, meta_len, body_len, data_end)
       when is_integer(offset) and is_integer(meta_len) and is_integer(body_len) do
    offset >= byte_size(@magic) and meta_len >= 8 and body_len >= 0 and
      offset + meta_len + body_len <= data_end
  end

  defp block_within?(_offset, _meta_len, _body_len, _data_end), do: false

  # Every dictionary of the file: per id, the dictionary and the deltas
  # after it in footer order, joined once.
  defp read_all_dictionaries(%{dictionaries: blocks, opts: opts} = reader) do
    blocks
    |> distinct_blocks!()
    |> Enum.reduce(%{}, &read_dictionary(reader, &1, &2))
    |> Map.new(fn {id, pieces} ->
      {id, Stream.concat_dictionary(id, Enum.reverse(pieces), opts)}
    end)
    |> check_inner_indices!(reader)
  end

  # A dictionary whose values hold dictionary columns of their own is
  # read before the registry exists. At the :full level the indices of
  # those columns are checked here, once it does.
  defp check_inner_indices!(dictionaries, %{opts: opts, schema: schema}) do
    if opts[:validate] == :full do
      Enum.each(dictionaries, &check_inner_indices!(&1, dictionaries, schema))
    end

    dictionaries
  end

  defp check_inner_indices!({id, values}, dictionaries, schema) do
    field = Arrow.value_field(Arrow.find_by_dictionary_id(schema, id))
    opts = [level: :full, dictionaries: dictionaries, field: field]

    with [_ | _] <- Stream.dictionary_ids(%{fields: field.children, metadata: %{}}),
         {:error, reason} <- Arrow.validate(values, opts) do
      malformed!("dictionary #{id}: " <> reason)
    end
  end

  # A Block that is listed more than once is read once. The others must
  # not overlap: the dictionaries are then read from different bytes of
  # the file, so that what the deltas add up to is bounded by its size,
  # however many Blocks the footer lists.
  defp distinct_blocks!(blocks) do
    blocks = Enum.uniq(blocks)
    check_disjoint!(sorted_blocks(blocks), 0, "dictionary")
    blocks
  end

  defp sorted_blocks(blocks) do
    blocks
    |> Enum.filter(&match?(%{offset: offset} when is_integer(offset), &1))
    |> Enum.sort_by(& &1.offset)
  end

  defp check_disjoint!([], _previous_end, _kind), do: :ok

  defp check_disjoint!([%{offset: offset} | _], previous_end, kind) when offset < previous_end,
    do: malformed!("the #{kind} Blocks of the file overlap at offset #{offset}")

  # A Block with lengths that are not numbers is refused when it is read.
  defp check_disjoint!([%{offset: offset} = block | blocks], previous_end, kind) do
    case block do
      %{metaDataLength: meta_len, bodyLength: body_len}
      when is_integer(meta_len) and is_integer(body_len) and meta_len >= 0 and body_len >= 0 ->
        check_disjoint!(blocks, offset + meta_len + body_len, kind)

      _ ->
        check_disjoint!(blocks, previous_end, kind)
    end
  end

  defp read_dictionary(reader, block, dictionaries) do
    {message, body} = read_block(reader, block)

    {id, values, delta?} =
      Stream.read_dictionary_batch(message, body, reader.schema, reader.opts)

    case dictionaries do
      %{^id => pieces} when delta? ->
        Map.put(dictionaries, id, [values | pieces])

      %{^id => _pieces} ->
        malformed!(
          "the file has more than one dictionary for id #{id}; the Arrow file format " <>
            "does not allow replacing a dictionary"
        )

      _ when delta? ->
        malformed!("delta DictionaryBatch for id #{id}, which has no dictionary to extend")

      _ ->
        Map.put(dictionaries, id, [values])
    end
  end

  defp read_batches(%{batches: blocks} = reader, dictionaries) do
    guard(fn -> {:ok, Enum.map(blocks, &read_batch!(reader, &1, dictionaries))} end)
  end

  defp read_batch!(reader, block, dictionaries) do
    {message, body} = read_block(reader, block)
    opts = body_opts(reader, dictionaries)
    Stream.read_record_batch(message, body, reader.schema, opts)
  end

  # The :full level checks dictionary indices, which needs the registry;
  # read it when the caller has not.
  defp body_opts(%{opts: opts, dictionaries: blocks} = reader, dictionaries) do
    case {opts[:validate], dictionaries} do
      {:basic, _} -> opts
      {:full, nil} when blocks == [] -> opts
      {:full, nil} -> [dictionaries: read_all_dictionaries(reader)] ++ opts
      {:full, dictionaries} -> [dictionaries: dictionaries] ++ opts
    end
  end

  @spec malformed!(String.t()) :: no_return()
  defp malformed!(message), do: raise(Arrow.DecodeError, kind: :malformed, message: message)

  @spec unsupported!(String.t()) :: no_return()
  defp unsupported!(message), do: raise(Arrow.DecodeError, kind: :unsupported, message: message)
end
