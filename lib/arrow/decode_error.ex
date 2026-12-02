# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.DecodeError do
  @moduledoc """
  Error returned by the decoders (`Arrow.Ipc.Stream.decode/2` and its
  incremental decoder, `Arrow.Ipc.File.decode/2` and its reader,
  `Arrow.Json.decode/1`) and raised by their `decode!` variants.

  The `:kind` field classifies the failure:

  - `:unsupported` — the input is (or may be) valid Arrow that this
    library does not read:
    - types outside the data model: Union, `BinaryView` / `Utf8View`,
      `ListView` / `LargeListView`, `RunEndEncoded`, `Float16`;
    - type parameters no layout exists for, such as a 24-bit integer or
      a 16-bit time;
    - big-endian payloads;
    - delta dictionaries;
    - a dictionary replaced after record batches that used it, in
      `Arrow.Ipc.Stream.decode/2` only — the incremental decoder reads
      such streams;
    - Tensor and SparseTensor messages;
    - body compression this runtime cannot undo: ZSTD on OTP releases
      before 28, an LZ4 frame that needs an external dictionary or is in
      the legacy frame format, a codec or method other than `LZ4_FRAME`
      / `ZSTD` per buffer;
    - input beyond a limit of the decoder: a message larger than
      `:max_message_size`, a batch or array of more rows than
      `:max_rows`.
  - `:malformed` — the input is corrupt, truncated, or internally
    inconsistent: bad framing or magic, metadata that is not a valid
    FlatBuffers buffer (including metadata whose tables are shared or
    nested beyond what its size justifies), descriptors that point
    outside the body, arrays that fail `Arrow.validate/2`, compressed
    buffers that do not decompress to their declared length. Legacy
    (pre-0.15, no continuation marker) framing inside an IPC *file* also
    surfaces here, as it is indistinguishable from a corrupt Block
    offset; in a stream it is read.

  The decoders never raise anything else for any input, and never return
  data that has not passed `Arrow.validate/2`.
  """

  defexception [:kind, :message]

  @type kind :: :unsupported | :malformed
  @type t :: %__MODULE__{kind: kind(), message: String.t()}
end
