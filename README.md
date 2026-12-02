<!--
  SPDX-FileCopyrightText: 2026 Lars Wikman
  SPDX-License-Identifier: Apache-2.0
-->

# arrow

Pure-Elixir [Apache Arrow](https://arrow.apache.org/): the columnar data
model and the IPC stream and file formats, with no NIFs and no runtime
dependencies. Written with embedded (Nerves) devices in mind — few
modules, small code, incremental reading and writing, and decoders that
can be pointed at input you do not trust.

Verified against the upstream `arrow-testing` cross-language corpus and
Apache's `archery` integration runner, with pyarrow-produced golden
files in the default test suite.

## Install

```elixir
{:arrow, "~> 0.2.0"}
```

Requires Elixir 1.18 or later (for the built-in `JSON` module) on OTP 27
or later. Reading ZSTD-compressed data needs OTP 28.

Upgrading from 0.1? The structs are gone; see the
[changelog](CHANGELOG.md).

## Quick start

Everything is a plain map described by a typespec — there are no
structs. `Arrow` builds schemas, fields and record batches, `Arrow.Type`
the logical types, and `Arrow.Array` the columns:

```elixir
alias Arrow.{Array, Type}

schema =
  Arrow.schema([
    Arrow.field("id", Type.int32(), nullable: false),
    Arrow.field("name", Type.utf8()),
    Arrow.field("tags", Type.list(), children: [Arrow.field("item", Type.utf8())])
  ])

batch =
  Arrow.record_batch(schema, [
    Array.from_list(Type.int32(), [1, 2, 3]),
    Array.from_list(Type.utf8(), ["a", nil, "c"]),
    Array.from_list(Enum.at(schema.fields, 2), [["x", "y"], [], nil])
  ])

binary = Arrow.Ipc.Stream.encode(schema, [batch])

{:ok, %{schema: ^schema, batches: [decoded]}} = Arrow.Ipc.Stream.decode(binary)

Enum.map(decoded.columns, &Array.to_list/1)
#=> [[1, 2, 3], ["a", nil, "c"], [["x", "y"], [], nil]]
```

`Arrow.Ipc.File.encode/3` and `decode/2` do the same for the file
format. Decoders return `{:ok, payload}` or
`{:error, %Arrow.DecodeError{kind: :unsupported | :malformed}}`; the
`decode!` variants raise it.

### Reading values

```elixir
column = hd(decoded.columns)

Array.to_list(column)                    # the whole column as a list, nil for null
Array.at(column, 1)                      # one slot, without converting the rest
Array.slice(column, 1, 2)                # a zero-copy range, as an array
Array.reduce(column, 0, &(&1 + &2))      # fold without building the list
Array.stream(column)                     # lazily, 1024 slots at a time
Array.concat([column, other])            # several arrays of one type as one
```

Floats that the BEAM cannot represent read (and write) as `:nan`,
`:infinity` and `:neg_infinity`. Dictionary-encoded columns hold indices;
the functions above take the dictionary registry (`%{id => array}`) that
the decoders return next to the batches:

```elixir
{indices, dictionary} = Array.dictionary_from_list(Type.utf8(), ["on", "off", "on"])
column = Array.dictionary(0, indices)
Array.to_list(column, %{0 => dictionary})
#=> ["on", "off", "on"]
```

### The maps

The constructors only fill defaults and check their arguments; the
result is the map you would write by hand, and you match on it as such:

```elixir
Type.int32()
#=> %{name: :int, bit_width: 32, signed: true}

Arrow.field("s", Type.utf8())
#=> %{name: "s", type: %{name: :utf8}, nullable: true, children: [], metadata: %{}, dictionary: nil}

Array.from_list(Type.int32(), [1, nil, 3])
#=> %{type: %{name: :int, bit_width: 32, signed: true}, length: 3, null_count: 1,
#     validity: <<0b101>>, values: <<1, 0, 0, 0, 0, 0, 0, 0, 3, 0, 0, 0>>}

case column do
  %{dictionary_id: id, indices: indices} -> ...       # dictionary-encoded
  %{type: %{name: :timestamp, unit: unit}} -> ...
  %{type: %{name: :utf8}, offsets: offsets, values: bytes} -> ...
end
```

`Arrow.Array.new/2` builds an array from buffers you already have, and
`Arrow.Buffer` packs and unpacks them. The module docs of `Arrow`,
`Arrow.Type` and `Arrow.Array` list every shape. `Arrow.validate/2`
checks that a batch or array is structurally sound; the encoders call
it and raise `ArgumentError` for data that is not.

## Incremental use

Nothing has to be in memory at once.

**Lazy streams.** `stream!/2` decodes any enumerable of
binaries lazily, and `encode_stream/3` encodes any enumerable of record
batches lazily; each holds one message at a time:

```elixir
alias Arrow.Ipc.Stream, as: ArrowStream

"log.arrows"
|> File.stream!(65_536)
|> ArrowStream.stream!(max_message_size: 1_000_000)
|> Enum.each(fn
  {:schema, schema} -> ...
  {:dictionary, id, values} -> ...
  {:record_batch, batch, dictionaries} -> ...   # the registry in effect for this batch
  :end_of_stream -> ...
end)

schema
|> ArrowStream.encode_stream(batches)            # batches: a list, a Stream, ...
|> Enum.into(File.stream!("out.arrows"))         # or Enum.each(&:gen_tcp.send(socket, &1))
```

The source can equally be a `Stream.resource/3` reading a socket or a
UART. Like `File.stream!/2`, the enumerable of `stream!/2` raises
(`Arrow.DecodeError`) on a bad or truncated stream, after the events
that came before the damage.

**Writing a stream** as batches come into being — every piece is iodata
that references your buffers; nothing is copied or flattened:

```elixir
{head, writer} = ArrowStream.writer(schema, dictionaries)
:ok = :gen_tcp.send(socket, head)

# for every batch:
{bytes, writer} = ArrowStream.write_batch(writer, batch)
:ok = :gen_tcp.send(socket, bytes)

# a dictionary may be replaced, or extended with a delta, between batches:
{bytes, writer} = ArrowStream.write_dictionary(writer, 0, new_values, delta: true)

# at the end:
:ok = :gen_tcp.send(socket, ArrowStream.finish(writer))
```

The writer checks that every batch has the stream's schema and that its
dictionaries have been written; it holds no data. The frame builders
underneath it (`schema_message_frame/1`, `record_batch_message_frame/1`,
`dictionary_batch_message_frame/4`, `eos/0`) build single messages
without those checks.

**Reading a stream** as bytes arrive, in chunks of any size, without
raising:

```elixir
decoder = ArrowStream.decoder(max_message_size: 1_000_000, max_rows: 100_000)

# for every chunk:
{:ok, events, decoder} = ArrowStream.feed(decoder, chunk)

for event <- events do
  case event do
    {:schema, schema} -> ...
    {:dictionary, id, values} -> ...
    {:record_batch, batch, dictionaries} -> ...   # the registry in effect for this batch
    :end_of_stream -> ...
  end
end

# when the source is exhausted:
:ok = ArrowStream.finish(decoder)
```

The decoder buffers the message in progress and nothing else, and small
chunks cost nothing extra: a megabyte arriving 64 bytes at a time is
copied once and its metadata parsed once.

**Appending to a file**, keeping no batch around:

```elixir
alias Arrow.Ipc.File, as: ArrowFile

{head, writer} = ArrowFile.writer(schema)
IO.binwrite(device, head)

# for every batch:
{bytes, writer} = ArrowFile.write_batch(writer, batch)
IO.binwrite(device, bytes)

# at the end:
IO.binwrite(device, ArrowFile.finish(writer))
```

A file whose writer never reached `finish/1` (the power went) has no
footer, but everything after its first 8 bytes is a valid stream, which
the incremental stream decoder reads up to the last complete batch.

**Reading one batch of a file** without loading the rest:

```elixir
{:ok, reader} = ArrowFile.open("log.arrow")
ArrowFile.batch_count(reader)
{:ok, dictionaries} = ArrowFile.read_dictionaries(reader)
{:ok, batch} = ArrowFile.read_batch(reader, 3)

# or all of them, lazily, one read per batch:
reader |> ArrowFile.stream!() |> Enum.each(fn batch -> ... end)

:ok = ArrowFile.close(reader)
```

`ArrowFile.reader/2` does the same over a binary, an open IO device, or
any function that serves byte ranges (a flash partition, an HTTP range
request).

### Memory: decoded buffers are sub-binaries

Decoding copies nothing: the buffers of a decoded array are sub-binaries
of the message (or of the whole binary) they came from. That is what
makes it cheap, and it means that **holding on to one small column keeps
all of those bytes alive**. When decoded data outlives its input, either
pass `copy: true` to the decoder, or copy what you keep:

```elixir
{:ok, payload} = Arrow.Ipc.Stream.decode(binary, copy: true)

kept = Arrow.Array.copy(column)   # also compacts a slice
```

## Untrusted input

The decoders are meant to be safe to expose to input from a peer you do
not control. For any bytes at all they return `{:ok, _}` or
`{:error, %Arrow.DecodeError{}}`; they do not raise, and the test suite
flips every bit of sample streams and files to hold them to that.

- **Metadata is parsed on a budget.** FlatBuffers lets many offsets
  point at one table, so a 3 KB schema can describe a billion fields.
  The metadata decoder charges every table and vector element it visits
  against the size of the buffer and stops when the buffer cannot
  account for the work (and at 64 levels of nesting). Such input is a
  `:malformed` error after microseconds.
- **Everything returned has passed `Arrow.validate/2`**: buffers are as
  large as the lengths claim, offsets stay within their values, types
  match the schema. `validate: :full` additionally walks the data —
  offsets are monotonic, null counts match the bitmaps, dictionary
  indices are in range — at a cost linear in the rows. Use it when the
  values will be trusted as well as the structure.
- **`max_message_size:`** bounds the bytes the incremental decoder will
  buffer for one message (default 64 MiB) and what a compressed body may
  expand to. A message that declares more is refused when its length is
  read. Set it to what the device can hold.
- **`max_rows:`** bounds the rows a batch or any array in it may declare
  (default 2^31 − 1). The length of most arrays is limited by their
  buffers, but a null column has none: a few bytes can declare 2^62
  rows. `Arrow.Array.to_list/2` refuses to build a list of more than
  2^20 such slots; `reduce/4` and `stream/2` walk them in constant
  memory. Set `max_rows` to what the application expects.
- **`copy: true`** (or `Arrow.Array.copy/1`) keeps a small result from
  pinning a large input, see above.

```elixir
decoder =
  Arrow.Ipc.Stream.decoder(
    max_message_size: 256 * 1024,
    max_rows: 10_000,
    validate: :full,
    copy: true
  )
```

Not checked: that `:utf8` values are valid UTF-8, and that field names
are.

## Format notes

- **Compression**: bodies compressed with `LZ4_FRAME` or `ZSTD` are
  decompressed on reading. LZ4 is implemented in Elixir; ZSTD uses OTP
  28's `:zstd` and is an `:unsupported` error on OTP 27. Nothing is
  compressed on writing.
- **Dictionaries**: a stream may replace a dictionary between batches,
  and streams and files may extend one with a *delta*. Both are read,
  and both can be written (`delta: true`). The incremental decoder hands
  every batch the registry in effect for it; a delta makes a new
  dictionary array (`Arrow.Array.concat/1`) and leaves the registries
  handed out earlier as they were.
  `Arrow.Ipc.Stream.decode/2` returns one registry for the whole stream:
  where a dictionary was replaced after batches used it, the entry is
  the old values followed by the new, and the batches after the
  replacement come back with their indices moved up to match, so that
  every batch reads correctly against the one registry. (A replacement
  that merely extends the old dictionary is used as it is.) It is an
  `:unsupported` error only when a moved index no longer fits its index
  type, or when the replaced dictionary is referred to from inside
  another dictionary. The file format has no replacement.
- **Legacy framing** (messages without the `0xFFFFFFFF` continuation
  marker, written before Arrow 0.15): accepted when reading streams and
  files, never written.

## Other things in the box

Arrow integration-test JSON, through the built-in `JSON` module:

```elixir
{:ok, %{schema: _, dictionaries: _, batches: _}} = Arrow.Json.decode(File.read!("fixture.json"))
iodata = Arrow.Json.encode(schema, [batch])
```

Null-aware logical equality across formats and producers:

```elixir
Arrow.Logical.payloads_equivalent?(from_stream, from_json)
```

Mix tasks for poking at IPC data from the command line, one message at a
time:

```sh
mix arrow.inspect data.arrow             # schema, batch row counts, dictionaries
mix arrow.convert data.arrow out.stream  # file ↔ stream, input auto-detected
```

## Coverage

Logical types (`Arrow.Type`): `null`, `bool`, `int` (8/16/32/64 bits,
signed + unsigned), `floating_point` (single / double), `utf8`,
`binary`, `date` (day / millisecond), `timestamp` (all units +
timezone), `time` (32 / 64 bits), `duration`, `fixed_size_binary`,
`fixed_size_list`, `list`, `struct`, `map`, `decimal` (32/64/128/256
bits), `interval` (year-month / day-time / month-day-nano),
`large_utf8`, `large_binary`, `large_list`. Dictionary-encoded fields
and columns.

IPC: stream framing, file format (magic + Footer + Block descriptors),
Schema, RecordBatch and DictionaryBatch messages (replacement and delta),
end-of-stream markers, legacy framing on reading, LZ4 and ZSTD body
decompression.

## Limitations

- Little-endian only. Big-endian IPC payloads are rejected on decode.
- Union (sparse + dense), `BinaryView` / `Utf8View`,
  `ListView` / `LargeListView`, `RunEndEncoded`, and `Float16` are
  rejected on decode and absent from the data model.
- Compression is read-only; ZSTD needs OTP 28; LZ4 frames that use an
  external dictionary or the legacy frame format are rejected.
- Every delta `DictionaryBatch` copies its dictionary (the result is a
  new, flat array), so a stream of many small deltas to a large
  dictionary is slow to read.
- `Arrow.Ipc.Stream.decode/2` rejects a dictionary replacement after a
  batch in the two cases named under "Format notes"; the incremental
  decoder reads them.
- Tensor and SparseTensor messages are rejected.
- `custom_metadata` on messages and file footers is neither read nor
  written (schema and field metadata is).
- Metadata nested more than 64 tables deep (a schema of some 60 nested
  levels) is rejected, as is metadata that reuses subtrees so heavily
  that it describes more than its size; no known producer writes either.
- A slice of a variable-size or list column is encoded with the whole
  values buffer (or child array) it shares with its source, which is
  valid but not compact. `Arrow.Array.copy/1` compacts it first.
- UTF-8 is not validated.
- The integration JSON format cannot carry NaN or infinities;
  `Arrow.Json.encode/3` raises for them.

## Footprint

Compiled for production (`MIX_ENV=prod`, Elixir 1.20 / OTP 29):

| | 0.1.0 | 0.2.0 |
| --- | --- | --- |
| modules (incl. 2 Mix tasks) | 136 | 17 |
| BEAM files, stripped | 234 KB | 136 KB |
| loaded code | 1,279 KB | 805 KB |
| runtime dependencies | Jason (27 modules, 382 KB loaded) | none |

The FlatBuffers metadata codec is 28 KB of the stripped size, in one
module.

## Development

```sh
mix test                          # always-run suite, incl. golden decode
                                  # tests against pyarrow-produced IPC
                                  # files (test/golden/)
./scripts/fetch_fixtures.sh       # one-time: clone apache/arrow-testing
mix test --include fixtures       # cross-language conformance suite
mix check                         # audit, warnings, format, credo, dialyzer, spelling
```

The `:dev` environment (`mix check`, `mix docs`, the `bin/` shims) pulls
in [lawik/flatbuf](https://github.com/lawik/flatbuf), the codec
generator, as a pinned git dependency until flatbuf 0.2.0 is on Hex.

### The metadata codec

`lib/arrow/ipc/flatbuf.ex` is generated by
[flatbuf](https://github.com/lawik/flatbuf) from the Arrow project's
FlatBuffers schemas, vendored verbatim under `priv/fbs/`. It has no
dependencies; flatbuf is needed only to regenerate it:

```sh
mix flatbuf.regen   # rewrite lib/arrow/ipc/flatbuf.ex
mix flatbuf.check   # fail if it differs from what would be generated (CI runs this)
```

Both are aliases in `mix.exs` for one argument list (`@flatbuf_args`),
which expands to:

```sh
mix flatbuf.gen priv/fbs/Message.fbs priv/fbs/File.fbs priv/fbs/Schema.fbs \
    priv/fbs/Tensor.fbs priv/fbs/SparseTensor.fbs \
    --out lib --single-module Arrow.Ipc.Flatbuf --root Message --root Footer \
    --no-json --no-verify --no-moduledoc
```

The output needs no post-processing. Do not edit it by hand.

### Cross-language integration

`bin/` holds the subprocess shims Apache's `archery integration` runner
drives, forwarding to the scripts under `scripts/` (repo-only, not part
of the Hex package). [integration/README.md](integration/README.md) has
the runbook.

```sh
mix run scripts/json_to_arrow.exs --json fixture.json --arrow out.arrow
mix run scripts/arrow_to_json.exs --arrow file.arrow --json out.json
mix run scripts/validate.exs --json fixture.json --arrow file.arrow
```

## License

Apache-2.0. This project is [REUSE](https://reuse.software/)-compliant:
every file carries SPDX licensing information (in-file headers or
`REUSE.toml`), license texts live in `LICENSES/`, and `NOTICE` carries
the attribution for the FlatBuffers schemas vendored from
[apache/arrow](https://github.com/apache/arrow). `reuse spdx` generates
an SPDX bill of materials. Not affiliated with the Apache Software
Foundation.
