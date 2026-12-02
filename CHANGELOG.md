<!--
  SPDX-FileCopyrightText: None
  SPDX-License-Identifier: CC0-1.0
-->

# Changelog

## v0.2.0

A rework for small devices and for input that cannot be trusted: 136
modules became 17, the runtime dependency is gone, streams and files can
be read and written a message at a time, with LZ4 or ZSTD compression,
and the decoders validate what they return. Almost every call site needs a change; the sections below
say which.

### Breaking: the data model

- The data model is plain maps described by typespecs; every struct is
  gone. `Arrow.Schema`, `Arrow.Field`, `Arrow.RecordBatch`, the 21
  `Arrow.Type.*` modules and the 36 `Arrow.Array.*` modules no longer
  exist — the library ships 62 fewer modules, which is what matters on
  the embedded targets it is meant for. Three modules hold the whole
  model:
  - `Arrow` — `t:Arrow.schema/0`, `t:Arrow.field/0`,
    `t:Arrow.dictionary_encoding/0`, `t:Arrow.record_batch/0`, their
    constructors `Arrow.schema/2`, `Arrow.field/3`,
    `Arrow.dictionary_encoding/3`, `Arrow.record_batch/3`, and the
    helpers that were `Arrow.Field.value_field/1` and
    `Arrow.Field.find_by_dictionary_id/2`.
  - `Arrow.Type` — a type is `%{name: atom, ...parameters}`:
    `%Arrow.Type.Int{bit_width: 32, signed: true}` is now
    `%{name: :int, bit_width: 32, signed: true}`, built by
    `Arrow.Type.int32()`. `Arrow.Type.DictionaryEncoding` became
    `t:Arrow.dictionary_encoding/0`.
  - `Arrow.Array` — one parameterised shape carrying its logical type:
    `%Arrow.Array.Int32{length: 3, null_count: 0, values: bin}` is now
    `%{type: %{name: :int, bit_width: 32, signed: true}, length: 3,
    null_count: 0, validity: nil, values: bin}`, built by
    `Arrow.Array.new(Arrow.Type.int32(), length: 3, values: bin)`.
    Parameters that were repeated on the array struct (`unit`,
    `timezone`, `precision`, `scale`, `byte_width`, `list_size`,
    `keys_sorted`) live only in `type`. `%Arrow.Array.Null{}` is
    `Arrow.Array.null/1`; `%Arrow.Array.Dictionary{}` is
    `%{dictionary_id: id, indices: array}` (`Arrow.Array.dictionary/2`).
- The constructors raise `ArgumentError` on missing or invalid
  parameters, replacing the structs' `@enforce_keys`.
- `Arrow.Type`'s `primitive_array_mod` function is removed (there are no
  array modules to resolve). `Arrow.Type.primitive_kind/1` additionally
  covers `:date`, `:time`, `:timestamp`, `:duration` and year-month
  `:interval`; `Arrow.Type.layout/1` is new.
- `Arrow.Logical.arrays_equal?/4` compares the arrays' `type` where it
  compared their struct names, so two arrays that differ only in a type
  parameter (say, the unit of two timestamp arrays) are no longer
  equal. `Arrow.Logical.equal?/2` tells a record batch from an array by
  its `:schema` and `:columns` keys.
- `Arrow.Array.length/1` and `Arrow.Array.null_count/1` accept a
  dictionary-encoded column (they report on its indices).

### Breaking: values

- `:floating_point` slots holding NaN or an infinity are the atoms
  `:nan`, `:infinity` and `:neg_infinity`, both when reading
  (`to_list/2`, `Arrow.Buffer.unpack_primitive/3`) and when building.
  Reading such a column used to raise `FunctionClauseError`.
  `Arrow.Logical` compares them like any other term, so a NaN slot equals
  a NaN slot.
- `Arrow.Json.encode/3` raises `ArgumentError` for a float column with a
  non-finite slot (the integration JSON format has no representation for
  it), and `Arrow.Json.decode/1` reports anything but a number in a float
  column as `:malformed`.
- Jason is no longer a dependency. `Arrow.Json` uses the `JSON` module
  built into Elixir 1.18; the library now has no runtime dependencies.
  Code that relied on Jason arriving transitively needs its own
  dependency.

### Breaking: encoding

- The encoders validate. `Arrow.Ipc.Stream.encode/3`,
  `Arrow.Ipc.File.encode/3` and the frame builders run `Arrow.validate/2`
  on every batch and dictionary and raise `ArgumentError` naming the
  column for one that is inconsistent — a column shorter than the batch,
  a buffer smaller than its length requires, an array whose type is not
  its field's. 0.1.0 wrote such batches out as corrupt streams.
- They also raise for a batch whose schema is not the one being written,
  for a dictionary id no field of the schema uses, and for a schema with
  a field name, metadata key or timezone that is not valid UTF-8.
- A buffer longer than its array needs is written at the size the array
  needs.
- Schema metadata is byte-for-byte different where a schema repeats a
  string (identical strings are stored once); it decodes to the same
  schema everywhere. Record batch bodies are unchanged.

### Breaking: decoding

- The decoders validate. Everything `Arrow.Ipc.Stream` and
  `Arrow.Ipc.File` return has passed `Arrow.validate/2` at the `:basic`
  level, or at `:full` with `validate: :full`. Input that 0.1.0 decoded
  into arrays that crashed later — a node claiming more rows than its
  buffers hold, offsets pointing outside the values — is now a
  `:malformed` error from the decoder.
- A stream that replaces a dictionary after record batches have used it
  used to come back from `Arrow.Ipc.Stream.decode/2` with only the later
  dictionary in its registry, so that the earlier batches silently read
  the wrong values. The registry entry is now the old values followed by
  the new ones, and the batches after the replacement have their indices
  moved up accordingly: every batch reads correctly against the one
  registry, but the indices of those batches are no longer the ones in
  the stream. A replacement that only extends the old dictionary is used
  as it is. Where an index would not fit its type once moved, or the
  dictionary is referred to by another dictionary's values, the stream is
  an `:unsupported` error; the incremental decoder reads all of them. A
  file with two dictionaries for one id is `:malformed`, as are
  dictionary Blocks that overlap one another.
- A schema with a field name, metadata key or timezone that is not
  valid UTF-8 is `:malformed`: these are handed out as Elixir strings.
  Metadata values are bytes and are passed through as they are.
- A file whose record batch Blocks overlap, or list a batch more than
  once, is `:malformed`.
- A batch or array that declares more than 2^31 − 1 rows is an
  `:unsupported` error unless `max_rows:` says otherwise (see below).
- A dictionary field without an index type reads as signed 32-bit
  indices, as the format specifies; it used to crash.
- Metadata nested more than 64 tables deep, or describing more tables
  than its size can account for, is `:malformed` (see Security).
- `decode/1` became `decode/2` (options), `decode!/1` became `decode!/2`.
  The one-argument calls work as before.
- The generated `Arrow.Ipc.Flatbuf.*` modules (60 of them, undocumented)
  are replaced by a single internal codec module, and the
  internal `Arrow.Ipc.Metadata.encode_schema/1`, `decode_schema/1`,
  `encode_record_batch/1` and `decode_record_batch/3` are gone.

### Security

- **Metadata that describes more than it contains.** FlatBuffers offsets
  may point at the same table any number of times. A schema in which
  every field's `children` pointed twice at the same child, twenty
  levels deep, was a 2.8 KB message describing two million fields, and
  decoding it took 5–7 seconds and 630 MB before failing; thirty levels
  would not have finished. The metadata codec is regenerated with
  flatbuf 0.2.0, whose decoder charges every table and vector element it
  visits against a budget derived from the size of the buffer and limits
  nesting to 64. Such a message is now a `:malformed` error in about 0.2
  milliseconds, at any depth, from `Arrow.Ipc.Stream.decode/2`, the
  incremental decoder, `Arrow.Ipc.File.decode/2` and
  `Arrow.Ipc.File.reader/2` (the footer's schema).
- The decoders no longer rescue a list of exception types around the
  metadata parser: the codec returns error tuples and the conversion
  from its output is total, so the only thing a decoder can raise
  internally is `Arrow.DecodeError`.
- See "Decoding" above for the validation that keeps malformed batches
  from reaching code that walks them.
- With `copy: true`, a nested array whose offsets point outside its
  child between the first and the last (which the `:basic` level of
  validation does not look at) is a `:malformed` error. The copy follows
  those offsets, and what it makes is validated again.
- The incremental decoder bounds what a chunk full of delta
  dictionaries costs, see "Delta dictionaries" under "Added".

### Added

- **Building and reading values** (`Arrow.Array`): `from_list/2` builds
  an array of any supported type, nested ones included, from Elixir
  values (`Date`, `Time`, `DateTime`, `NaiveDateTime` and `Decimal`-style
  integers where the type calls for them); `dictionary_from_list/3`
  dictionary-encodes; `to_list/2` converts back, `at/3` reads one slot,
  `slice/3` takes a zero-copy range, `reduce/4` and `stream/2` walk a
  column in constant memory, and `copy/1` detaches an array from the
  binary it was decoded from, compacting slices.
- **`Arrow.validate/2`**, with levels `:basic` (O(arrays)) and `:full`
  (O(rows): offset monotonicity, null counts, dictionary index bounds,
  and that the non-null values of `:utf8` and `:large_utf8` arrays are
  valid UTF-8 — so `validate: :full` on a decoder rejects strings that
  are not).
- **`Arrow.Array.concat/1`** joins arrays of one type end to end — every
  layout, nested ones and dictionary-encoded columns included, slices
  too — in time linear in the result.
- **Incremental stream decoding**: `Arrow.Ipc.Stream.decoder/1`,
  `feed/2`, `finish/1` decode a stream as its bytes arrive, in chunks of
  any size, buffering only the message in progress. Record batch events
  carry the dictionary registry in effect for that batch. Chunks may be
  tiny: a message is copied once and its metadata parsed once, however
  many chunks it arrives in.
- **Lazy streams**: `Arrow.Ipc.Stream.stream!/2` decodes any enumerable
  of binaries (`File.stream!/2`, a `Stream.resource/3` around a socket)
  into a lazy enumerable of the decoder's events, raising
  `Arrow.DecodeError` on a bad or truncated stream;
  `Arrow.Ipc.Stream.encode_stream/4` encodes an enumerable of record
  batches into a lazy enumerable of iodata frames, for
  `Enum.into(File.stream!(path))`; `Arrow.Ipc.File.stream!/1` is a lazy
  enumerable of the batches of a file, reading one message per batch.
- **Incremental stream writing**: `Arrow.Ipc.Stream.writer/3`,
  `write_dictionary/4`, `write_batch/2`, `finish/1`, the same functions
  as the file writer. It checks that batches have the stream's schema
  and that their dictionaries have been written, and takes replacement
  and delta dictionaries between batches.
- **Delta dictionaries** (`DictionaryBatch` with `isDelta`) are read in
  streams and files — the dictionary becomes the concatenation of what
  it was and the delta — and written with the `delta: true` option of
  `Arrow.Ipc.Stream.dictionary_batch_message_frame/4` and of both
  writers' `write_dictionary/4`. `Arrow.Ipc.Stream.decode/2` and the
  file readers join a dictionary and its deltas once. The incremental
  decoder, whose every event carries the dictionary as it then stands,
  joins once per `feed/2` call: the dictionary after each delta of a
  chunk is a prefix of one array, sharing its buffers, so the events of
  a call hold one copy of a dictionary however many deltas the chunk
  has, and the work of the call is linear in its size. (A call that
  reads a delta still copies the dictionary: a stream that arrives a
  delta at a time costs deltas × dictionary.) For streams with deltas,
  the layout of those arrays depends on how the stream was cut into
  chunks; their values do not.
- **Legacy framing in files**: files written before Arrow 0.15, whose
  messages have no continuation marker, are read, as such streams
  already were. The `0.14.1` gold files of `arrow-testing` are part of
  the fixtures suite.
- **iodata encoders**: `encode_to_iodata/4` on both formats, and frame
  builders that return iodata referencing the caller's buffers. Encoding
  no longer copies buffer contents; `encode/4` flattens once at the end.
- **Random access to files**: `Arrow.Ipc.File.reader/2` (over a binary,
  an IO device, or a function serving byte ranges), `open/2`, `close/1`,
  `batch_count/1`, `batch_length/2`, `read_batch/2`,
  `read_dictionaries/1` read the footer and then only the messages asked
  for.
- **Incremental file writing**: `Arrow.Ipc.File.writer/3`,
  `write_dictionary/4`, `write_batch/2`, `finish/1`. A file cut short
  before `finish/1` is readable as a stream.
- **Decompression**: record batch and dictionary bodies compressed with
  `LZ4_FRAME` (implemented in Elixir: linked and independent blocks,
  checksums, content size, concatenated and skippable frames) or `ZSTD`
  (OTP 28's `:zstd`; `:unsupported` on OTP 27) are decompressed on
  reading. 0.1.0 rejected them.
- **Compression**: `compression: :lz4_frame | :zstd` (and
  `compression_level:` for ZSTD) on every encode path —
  `Arrow.Ipc.Stream.encode/4`, `encode_to_iodata/4`, `encode_stream/4`,
  `writer/3`, `record_batch_message_frame/2`,
  `dictionary_batch_message_frame/4`, and `Arrow.Ipc.File.encode/4`,
  `encode_to_iodata/4`, `writer/3` — compresses record batch and
  dictionary bodies, each buffer on its own as the format defines. The
  options are a new last argument (the dictionaries stay where they
  were), and may take the place of the dictionaries when there are none:
  `encode(schema, batches, compression: :lz4_frame)`. LZ4 is a
  pure-Elixir compressor; ZSTD is OTP 28's and raises `ArgumentError` on
  OTP 27, where the option is given. A body that compression does not
  make smaller is written plain, byte for byte as without the option. A
  file's footer records the compressed lengths, so random access is
  unchanged. `mix arrow.convert` takes `--compression lz4|zstd`. Checked
  against pyarrow 26, which reads the streams and files of both codecs
  back equal to the uncompressed ones.
- **Decoder options**, on every decoder: `validate:` (`:basic` |
  `:full`), `max_message_size:` (bytes buffered for one message, and
  what a compressed body may expand to; default 64 MiB for the
  incremental decoder), `max_rows:` (rows a batch or array may declare;
  default 2^31 − 1) and `copy:` (copy every buffer out of the input).
- `mix arrow.inspect` and `mix arrow.convert` work a message at a time
  and no longer load their input. Converting a stream to a file writes
  a dictionary when a record batch follows it, as it is by then: a
  dictionary that is replaced before any batch has used it converts
  (only a replacement of one that batches have used cannot go into a
  file), and deltas with no batch between them become one.
- `mix flatbuf.regen` and `mix flatbuf.check` regenerate, and check, the
  metadata codec; CI fails when it drifts from the schemas.

### Performance

Measured on Elixir 1.20 / OTP 29, x86-64; before → after.

- Footprint: 136 modules → 17; stripped BEAM size 234 KB → 144 KB;
  loaded code 1,279 KB → 858 KB, plus Jason's 27 modules and 382 KB
  that are no longer loaded at all. (Of the 144 KB, the metadata codec
  is 28 and body compression 11.)
- Compression, new: a record batch of 100,000 rows of `int64` and
  `utf8` (2.9 MB) is written in 33 ms with LZ4 (to 0.9 MB) and 3.6 ms
  with ZSTD (to 0.5 MB), and read back in 12 ms and 3.2 ms; plain, both
  take microseconds, as nothing is copied. A batch that does not shrink
  costs the attempt (a one-row batch: 6 µs with LZ4, 16 µs with ZSTD,
  against 5 µs) and is written plain.
- `validate: :full` on that batch takes 7.5 ms, of which the UTF-8 check
  is about 4.5 ms.
- `Arrow.Ipc.Stream.decode/2` on 4,000 one-value deltas to a dictionary
  of 100,000 strings (1.4 MB): 20 ms. The incremental decoder, which
  hands out the dictionary as it stands after every delta, takes 35 ms
  for the same stream fed in one piece (50 ms with a record batch after
  every delta), and its 4,003 events hold 1.6 MB of dictionary between
  them; fed 100 bytes at a time it joins 4,000 times, 0.2 to 0.6 s.
- `mix arrow.convert` of a stream with 1,000 such deltas, a batch after
  each, to a file: 50 ms. (It compares buffers before it compares
  values to tell a dictionary that grew from one that was replaced.)
- `to_list/2` is linear. A `list<int32>` column of 80,000 rows: 24 s →
  56 ms. A dictionary column of 80,000 rows over 80,000 entries: 7.6 s →
  11 ms. A million `int64`: 492 ms → 72 ms.
- Packing: a million validity flags 286 ms and 111 MB peak → 5 ms and
  1 MB; a million `int64` 147 ms and 108 MB → 77 ms and 36 MB.
- Encoding a record batch of 8 MB: peak memory 16 MB → 9 MB for
  `encode/3`, 8 MB → none for the iodata frame.

### Housekeeping

- CI tests on Elixir 1.18 / OTP 27, 1.19 / OTP 28 and 1.20 / OTP 29.
- Dependencies updated; the unused `:igniter` development dependency is
  gone, and with it the `mint` / `req` chain `mix hex.audit` flagged.
- `:logger` is no longer listed in `extra_applications`.

## v0.1.0

Initial release.

- Pure-Elixir Apache Arrow columnar data model: `Null`, `Bool`,
  `Int{8,16,32,64}` (signed + unsigned), `Float{32,64}`, `Utf8`,
  `Binary`, `Date{32,64}`, `Timestamp`, `Time{32,64}`, `Duration`,
  `FixedSizeBinary`, `FixedSizeList`, `List`, `Struct`, `Map`,
  `Decimal{32,64,128,256}`, `Dictionary`, `Interval` (`YEAR_MONTH` /
  `DAY_TIME` / `MONTH_DAY_NANO`), `LargeUtf8`, `LargeBinary`,
  `LargeList`.
- IPC stream and file formats: RecordBatch + DictionaryBatch messages,
  end-of-stream markers, file footer and Block descriptors.
- Arrow integration-test JSON reader and writer (`Arrow.Json`).
- Typed decode errors: decoders return `{:error, %Arrow.DecodeError{}}`
  with kind `:unsupported` or `:malformed`, plus raising `decode!/1`
  variants.
- Null-aware logical comparator (`Arrow.Logical`).
- CLI mix tasks: `mix arrow.inspect` (schema, batch row counts, and
  dictionary summary of an IPC file or stream) and `mix arrow.convert`
  (file ↔ stream, dictionaries preserved).
- Archery integration scripts (`scripts/*.exs`) with subprocess shims
  under `bin/` — repo-only development tooling, not part of the Hex
  package.
- Conformance-tested against the apache/arrow-testing fixture corpus
  and pyarrow-produced golden files.
- FlatBuffers metadata codec generated from the vendored apache/arrow
  `.fbs` schemas; the generated code is dependency-free.
- REUSE-compliant licensing metadata: SPDX headers / `REUSE.toml`
  annotations on every file, license texts under `LICENSES/`, and a
  `NOTICE` file carrying the Apache Arrow attribution for the vendored
  `.fbs` schemas.

Limitations: little-endian only; no Union, `BinaryView` / `Utf8View`,
`ListView` / `LargeListView`, `RunEndEncoded`, or `Float16`; no IPC
body compression.
