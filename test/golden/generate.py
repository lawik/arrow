#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
"""Regenerates the golden IPC files in this directory with pyarrow.

The .stream / .arrow files committed here are external ground truth for
the always-run test suite (test/arrow/golden_test.exs): bytes produced
by the reference C++ implementation via pyarrow, decoded by this
library, and asserted against the literal values below.

Last generated with pyarrow 24.0.0:

    python3 -m venv /tmp/pyarrow-venv
    /tmp/pyarrow-venv/bin/pip install pyarrow lz4
    /tmp/pyarrow-venv/bin/python test/golden/generate.py

Pass generator names to regenerate only some of the files. The
compressed_mixed_*, compressed_big_* and lz4_frames.txt files were last
generated with pyarrow 26.0.1 and lz4 4.4.5 (liblz4 1.9.4):

    /tmp/pyarrow-venv/bin/python test/golden/generate.py \
        compressed_mixed compressed_big lz4_frames

Those three are asserted by test/arrow/ipc/compression_test.exs, which
recomputes the expected values from the same formulas as below.

The dictionary_delta.* and dictionary_replacement.stream files were
generated with pyarrow 26.0.1 and are asserted by
test/arrow/ipc/streaming_test.exs.
"""

import base64
import decimal
import hashlib
import os
import sys

import pyarrow as pa

HERE = os.path.dirname(os.path.abspath(__file__))


def write(name, schema, batches):
    with pa.output_stream(os.path.join(HERE, name + ".stream")) as sink:
        with pa.ipc.new_stream(sink, schema) as writer:
            for batch in batches:
                writer.write_batch(batch)
    with pa.output_stream(os.path.join(HERE, name + ".arrow")) as sink:
        with pa.ipc.new_file(sink, schema) as writer:
            for batch in batches:
                writer.write_batch(batch)


def primitives():
    schema = pa.schema(
        [
            pa.field("i32", pa.int32()),
            pa.field("u8", pa.uint8()),
            pa.field("f64", pa.float64()),
            pa.field("b", pa.bool_()),
            pa.field("s", pa.utf8()),
            pa.field("bin", pa.binary()),
            pa.field("d32", pa.date32()),
            pa.field("ts_us", pa.timestamp("us", tz="UTC")),
            pa.field("dec", pa.decimal128(10, 2)),
        ]
    )
    batch = pa.record_batch(
        [
            pa.array([1, None, 3, -2147483648, 2147483647], type=pa.int32()),
            pa.array([0, 255, None, 7, 1], type=pa.uint8()),
            pa.array([1.5, None, -0.25, 1e308, 0.0], type=pa.float64()),
            pa.array([True, None, False, True, False], type=pa.bool_()),
            pa.array(["", None, "hé", "arrow", "z"], type=pa.utf8()),
            pa.array([b"\x00\x01", None, b"", b"\xff\x00", b"abc"], type=pa.binary()),
            pa.array([0, 1, None, 19000, -1], type=pa.date32()),
            pa.array(
                [0, 1700000000000000, None, -1, 86400000000],
                type=pa.timestamp("us", tz="UTC"),
            ),
            pa.array(
                [
                    decimal.Decimal("1.23"),
                    None,
                    decimal.Decimal("-99999999.99"),
                    decimal.Decimal("0.01"),
                    decimal.Decimal("0.00"),
                ],
                type=pa.decimal128(10, 2),
            ),
        ],
        schema=schema,
    )
    write("primitives", schema, [batch])


def nested():
    schema = pa.schema(
        [
            pa.field("l", pa.list_(pa.int32())),
            pa.field(
                "st",
                pa.struct([pa.field("a", pa.int32()), pa.field("b", pa.utf8())]),
            ),
            pa.field("m", pa.map_(pa.utf8(), pa.int32())),
        ]
    )
    batch = pa.record_batch(
        [
            pa.array([[1, 2, 3], [], None, [None, 5]], type=pa.list_(pa.int32())),
            pa.array(
                [{"a": 1, "b": "x"}, None, {"a": None, "b": "y"}, {"a": 4, "b": ""}],
                type=schema.field("st").type,
            ),
            pa.array(
                [[("k1", 1), ("k2", 2)], [], None, [("k3", None)]],
                type=pa.map_(pa.utf8(), pa.int32()),
            ),
        ],
        schema=schema,
    )
    write("nested", schema, [batch])


def dictionary():
    indices = pa.array([0, 1, None, 0, 2, 1], type=pa.int8())
    values = pa.array(["a", "b", "c"], type=pa.utf8())
    dict_array = pa.DictionaryArray.from_arrays(indices, values)
    schema = pa.schema([pa.field("d", dict_array.type)])
    batch = pa.record_batch([dict_array], schema=schema)
    write("dictionary", schema, [batch])


def dictionary_batch(indices, values):
    array = pa.DictionaryArray.from_arrays(
        pa.array(indices, type=pa.int8()), pa.array(values, type=pa.utf8())
    )
    return pa.record_batch([array], schema=pa.schema([pa.field("d", array.type)]))


def dictionary_delta():
    # Each batch's dictionary extends the previous one, and the writers
    # are asked to send only the new entries (isDelta = true). In the
    # file the deltas sit between the record batches.
    batches = [
        dictionary_batch([0, 1, None, 0], ["a", "b"]),
        dictionary_batch([2, 0, 3], ["a", "b", "c", "d"]),
        dictionary_batch([4, None, 1], ["a", "b", "c", "d", "e"]),
    ]
    options = pa.ipc.IpcWriteOptions(emit_dictionary_deltas=True)
    schema = batches[0].schema
    with pa.output_stream(os.path.join(HERE, "dictionary_delta.stream")) as sink:
        with pa.ipc.new_stream(sink, schema, options=options) as writer:
            for batch in batches:
                writer.write_batch(batch)
    with pa.output_stream(os.path.join(HERE, "dictionary_delta.arrow")) as sink:
        with pa.ipc.new_file(sink, schema, options=options) as writer:
            for batch in batches:
                writer.write_batch(batch)


def dictionary_replacement():
    # Without deltas, a stream writer sends a batch's dictionary whole
    # whenever it differs from the previous one: a replacement. (The file
    # format has none, so there is no .arrow file.)
    batches = [
        dictionary_batch([0, 1, None], ["a", "b"]),
        dictionary_batch([1, 0], ["x", "y"]),
        dictionary_batch([0, 2, None, 1], ["x", "y", "z"]),
    ]
    with pa.output_stream(os.path.join(HERE, "dictionary_replacement.stream")) as sink:
        with pa.ipc.new_stream(sink, batches[0].schema) as writer:
            for batch in batches:
                writer.write_batch(batch)


def empty():
    schema = pa.schema([pa.field("n", pa.int32()), pa.field("s", pa.utf8())])
    batch = pa.record_batch(
        [pa.array([], type=pa.int32()), pa.array([], type=pa.utf8())],
        schema=schema,
    )
    write("empty", schema, [batch])


def compressed():
    """LZ4-compressed bodies of a tiny batch."""
    schema = pa.schema([pa.field("i", pa.int64()), pa.field("s", pa.utf8())])
    batch = pa.record_batch(
        [
            pa.array([1, 2, None, 4, 5], type=pa.int64()),
            pa.array(["aaaa", "bbbb", None, "cccc", "dddd"], type=pa.utf8()),
        ],
        schema=schema,
    )
    options = pa.ipc.IpcWriteOptions(compression="lz4")
    with pa.output_stream(os.path.join(HERE, "compressed.stream")) as sink:
        with pa.ipc.new_stream(sink, schema, options=options) as writer:
            writer.write_batch(batch)
    with pa.output_stream(os.path.join(HERE, "compressed.arrow")) as sink:
        with pa.ipc.new_file(sink, schema, options=options) as writer:
            writer.write_batch(batch)


def write_compressed(name, schema, batches, codec):
    options = pa.ipc.IpcWriteOptions(compression=codec)
    with pa.output_stream(os.path.join(HERE, name + ".stream")) as sink:
        with pa.ipc.new_stream(sink, schema, options=options) as writer:
            for batch in batches:
                writer.write_batch(batch)
    with pa.output_stream(os.path.join(HERE, name + ".arrow")) as sink:
        with pa.ipc.new_file(sink, schema, options=options) as writer:
            for batch in batches:
                writer.write_batch(batch)


def compressed_mixed():
    """Both codecs over two batches of nullable, string, nested and
    dictionary columns plus an incompressible one (SHA-256 digests), which
    the writer stores uncompressed behind a -1 length prefix.

    Every value is a function of the global row number k, so the test can
    recompute it.
    """
    struct_type = pa.struct([pa.field("a", pa.int32()), pa.field("b", pa.utf8())])
    dict_type = pa.dictionary(pa.int8(), pa.utf8())
    schema = pa.schema(
        [
            pa.field("i", pa.int64()),
            pa.field("s", pa.utf8()),
            pa.field("l", pa.list_(pa.int32())),
            pa.field("st", struct_type),
            pa.field("d", dict_type),
            pa.field("h", pa.binary()),
        ]
    )

    def batch(rows):
        return pa.record_batch(
            [
                pa.array([None if k % 7 == 3 else k * 1000 for k in rows], type=pa.int64()),
                pa.array([None if k % 5 == 0 else f"row-{k % 10}" for k in rows], type=pa.utf8()),
                pa.array(
                    [None if k % 11 == 0 else [k, k + 1][: k % 3] for k in rows],
                    type=pa.list_(pa.int32()),
                ),
                pa.array(
                    [None if k % 13 == 0 else {"a": k, "b": "x" * (k % 4)} for k in rows],
                    type=struct_type,
                ),
                pa.DictionaryArray.from_arrays(
                    pa.array([None if k % 4 == 0 else k % 3 for k in rows], type=pa.int8()),
                    pa.array(["a", "b", "c"], type=pa.utf8()),
                ),
                pa.array([hashlib.sha256(str(k).encode()).digest() for k in rows], type=pa.binary()),
            ],
            schema=schema,
        )

    batches = [batch(range(0, 64)), batch(range(64, 128))]
    write_compressed("compressed_mixed_lz4", schema, batches, "lz4")
    write_compressed("compressed_mixed_zstd", schema, batches, "zstd")


def compressed_big():
    """Highly compressible columns large enough for multi-block LZ4 frames
    (160 KB per int64 buffer against 64 KB blocks) and long overlapping
    matches (the all-zero column)."""
    n = 20000
    schema = pa.schema(
        [
            pa.field("cycle", pa.int64()),
            pa.field("zero", pa.int32()),
            pa.field("f", pa.float64()),
        ]
    )
    batch = pa.record_batch(
        [
            pa.array([k % 16 for k in range(n)], type=pa.int64()),
            pa.array([0] * n, type=pa.int32()),
            pa.array([(k % 8) * 0.5 for k in range(n)], type=pa.float64()),
        ],
        schema=schema,
    )
    write_compressed("compressed_big_lz4", schema, [batch], "lz4")
    write_compressed("compressed_big_zstd", schema, [batch], "zstd")


def lz4_frames():
    """Raw LZ4 frames from the reference liblz4, covering frame features
    that pyarrow's writer never emits (it writes block-independent frames
    without checksums): linked blocks, block / content checksums, content
    size, stored blocks inside a frame.

    Sources: "text" is 200 KB of numbered lines (period 50 lines), "hash"
    is 64 chained SHA-256 digests (incompressible), "empty" is b"".
    """
    import lz4.frame as lz4f

    text = b"".join(b"line %d of the lz4 test vector\n" % (k % 50) for k in range(8000))[:200000]
    digests = []
    digest = b""
    for _ in range(64):
        digest = hashlib.sha256(digest).digest()
        digests.append(digest)
    sources = {"text": text, "hash": b"".join(digests), "empty": b""}
    small = lz4f.BLOCKSIZE_MAX64KB
    checks = dict(block_checksum=True, content_checksum=True, store_size=True)
    vectors = [
        ("independent", "text", dict(block_linked=False, block_size=small)),
        ("linked", "text", dict(block_linked=True, block_size=small, store_size=False)),
        ("linked_checksums", "text", dict(block_linked=True, block_size=small, **checks)),
        ("hc_4mb", "text", dict(block_linked=True, compression_level=9,
                                block_size=lz4f.BLOCKSIZE_MAX4MB)),
        ("stored_block", "hash", dict(block_linked=True, store_size=False)),
        ("stored_block_checksums", "hash", dict(block_linked=False, **checks)),
        ("empty", "empty", dict(store_size=False)),
        ("empty_checksums", "empty", dict(**checks)),
    ]
    with open(os.path.join(HERE, "lz4_frames.txt"), "w") as out:
        out.write("# SPDX-FileCopyrightText: None\n#\n# SPDX-License-Identifier: CC0-1.0\n#\n")
        out.write("# Generated by generate.py: <name> <source> <base64 LZ4 frame>\n")
        for name, source, kwargs in vectors:
            frame = lz4f.compress(sources[source], **kwargs)
            out.write(f"{name} {source} {base64.b64encode(frame).decode()}\n")


GENERATORS = [
    primitives,
    nested,
    dictionary,
    dictionary_delta,
    dictionary_replacement,
    empty,
    compressed,
    compressed_mixed,
    compressed_big,
    lz4_frames,
]

if __name__ == "__main__":
    wanted = sys.argv[1:]
    for generator in GENERATORS:
        if not wanted or generator.__name__ in wanted:
            generator()
    print(f"generated with pyarrow {pa.__version__}")
