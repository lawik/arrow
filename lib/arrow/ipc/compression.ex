# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.Ipc.Compression do
  # Arrow IPC body compression (`BodyCompressionMethod.BUFFER`), both ways.
  #
  # Every buffer of a compressed body is compressed on its own. Its bytes are
  # an 8-byte little-endian int64 uncompressed length followed by the
  # compressed data; a length of -1 means the rest of the buffer is stored
  # as-is, and zero-length buffers carry no prefix at all.
  #
  # decompress_body/3 turns such a body into a plain one: an 8-byte-aligned
  # binary plus rewritten buffer descriptors that Arrow.Ipc.Body can consume
  # unchanged.
  #
  # Codecs:
  #
  # - LZ4_FRAME: pure-Elixir LZ4 frame decoder (below). Supports
  #   block-independent and block-linked frames, compressed and stored
  #   blocks, the optional content size, header / block / content xxHash32
  #   checksums (all verified), concatenated frames and skippable frames.
  #   Frames that need an external dictionary (dictionary id) and the legacy
  #   frame format are rejected.
  # - ZSTD: OTP's :zstd module (OTP 28+), reached through its streaming API
  #   so the output stays bounded. On an OTP without :zstd a buffer that is
  #   actually ZSTD-compressed raises Arrow.DecodeError (kind :unsupported).
  #
  # Memory: the new body is one binary grown by appending (the runtime's
  # binary-append optimisation), and LZ4 matches are copied straight out of
  # it, so nothing is decompressed into a side buffer first. Live data peaks
  # at the compressed body (owned by the caller) plus the uncompressed body.
  # On top of that the runtime over-allocates a growing binary (it roughly
  # doubles the capacity on each reallocation, and trims it when the owning
  # process is next garbage collected), and superseded copies can linger
  # until that collection too.
  # Buffers stored uncompressed (-1) are copied into the new body, with one
  # exception: when no buffer of the batch is actually compressed the
  # original body is returned untouched and the descriptors simply skip the
  # 8-byte prefixes (zero copy).
  #
  # Hostile input: output never grows past the uncompressed length declared
  # in a buffer's prefix (ZSTD may overshoot by one 128 KiB output chunk
  # before it is noticed), nothing is allocated from a declared length, and
  # every malformed input raises Arrow.DecodeError (kind :malformed).
  #
  # Encode side: compress_body/3 takes the uncompressed buffers of a body
  # in order and returns descriptors, the body as iodata and its length,
  # in the shape Arrow.Ipc.Body.encode_to_iodata/2 produces them. Each
  # buffer becomes its int64 length prefix plus either the compressed data
  # or, when compressing does not make it smaller, the buffer itself
  # (prefix -1), which is then referenced rather than copied.
  #
  # - ZSTD: :zstd.compress/2, which takes iodata, so nothing is flattened.
  # - LZ4_FRAME: a pure-Elixir compressor (below) writing one standard
  #   frame per buffer: independent blocks, no checksums besides the
  #   header's, no content size, no dictionary. It is the usual greedy
  #   single-pass LZ4: a hash of the next five bytes looks up the last
  #   position that hashed alike, so the time is linear in the input.
  #   (Five rather than four, as the reference compressor does on 64-bit
  #   machines: on fixed-width columns of small values it finds the longer
  #   matches.)
  #
  #   The match table is an :atomics array: the one structure on the BEAM
  #   with O(1) in-place writes that is neither a process nor an ETS table
  #   nor garbage on the heap. One table of at most 2^14 slots (128 KiB,
  #   off heap) serves a whole compress_body/3 call. It is never cleared:
  #   it holds positions, and a candidate is only believed after its bytes
  #   were compared with the input, so a stale slot is merely a miss.
  #
  #   Memory: a buffer given as iodata is flattened once (a binary is used
  #   as it is). Each block is compressed into one binary grown by
  #   appending, so the peak is the input plus the compressed block, plus
  #   the runtime's over-allocation of a growing binary (up to about twice
  #   its size). A block that does not shrink is noticed before its
  #   literals are copied and is emitted as a stored block that references
  #   the input.
  @moduledoc false

  import Bitwise

  # :zstd only exists on OTP 28+; calls are guarded by zstd_available?/0.
  @compile {:no_warn_undefined, :zstd}

  @type buffer_desc :: %{offset: non_neg_integer(), length: non_neg_integer()}

  @typedoc """
  What a decoded `RecordBatch` table carries in its `compression` field:
  `nil` (uncompressed), or a `BodyCompression` table. A bare codec atom is
  accepted as well and implies the `BUFFER` method.
  """
  @type compression :: nil | atom() | %{codec: atom() | nil, method: atom() | nil}

  @lz4_magic 0x184D2204
  @lz4_legacy_magic 0x184C2102
  # LZ4 cannot expand by more than a factor of 255.
  @lz4_max_ratio 255

  # The frame's block maximum (BD byte ids 4..7).
  @lz4_block_sizes [65_536, 262_144, 1_048_576, 4_194_304]
  # The last five bytes of a block are literals and the last match starts
  # at least twelve bytes before its end, so shorter blocks have no match.
  @lz4_last_literals 5
  @lz4_mf_limit 12
  @lz4_max_offset 65_535
  @lz4_max_table_bits 14
  # Multiplicative hash of five bytes: the fifth is spread over the first
  # four (a 32-bit word) with one factor and the result multiplied by the
  # other. That one has 27 bits, so the product stays a small integer
  # (below 2^59) on a 64-bit VM.
  @lz4_hash_factor 0x4F1BBCD
  @lz4_hash_fifth 0x9E3779

  @mask32 0xFFFFFFFF
  @prime1 2_654_435_761
  @prime2 2_246_822_519
  @prime3 3_266_489_917
  @prime4 668_265_263
  @prime5 374_761_393

  ## ---------------------------------------------------------------------
  ## Entry point
  ## ---------------------------------------------------------------------

  @doc """
  Decompresses an IPC message body.

  Takes the batch's compression (see `t:compression/0`), its buffer
  descriptors and the body bytes; returns `{descriptors, body}` describing
  an uncompressed, 8-byte-aligned body. With `nil` both are returned as
  given.

  `max_size` bounds the uncompressed body: the buffers' declared
  uncompressed lengths are added up before anything is decompressed, and
  no buffer is allowed to grow past its declared length, so a body that
  would exceed the limit costs nothing.

  Raises `Arrow.DecodeError`: kind `:unsupported` for an unknown codec or
  method, an LZ4 frame that needs a dictionary, ZSTD on an OTP release
  without `:zstd`, or a body larger than `max_size`; kind `:malformed`
  for everything else.
  """
  @spec decompress_body(compression(), [buffer_desc()], binary(), pos_integer() | :infinity) ::
          {[buffer_desc()], binary()}
  def decompress_body(compression, descriptors, body, max_size \\ :infinity)

  def decompress_body(nil, descriptors, body, _max_size), do: {descriptors, body}

  def decompress_body(%{codec: codec, method: method}, descriptors, body, max_size) do
    if method != :BUFFER, do: unsupported("body compression method #{inspect(method)}")
    decompress_buffers(codec, descriptors, body, max_size)
  end

  def decompress_body(codec, descriptors, body, max_size),
    do: decompress_buffers(codec, descriptors, body, max_size)

  @doc """
  Whether ZSTD-compressed buffers can be decoded on this runtime.
  """
  @spec zstd_available?() :: boolean()
  def zstd_available?() do
    Code.ensure_loaded?(:zstd) and function_exported?(:zstd, :stream, 2)
  end

  ## ---------------------------------------------------------------------
  ## Buffers
  ## ---------------------------------------------------------------------

  defp decompress_buffers(codec, descriptors, body, max_size)
       when codec in [:LZ4_FRAME, :ZSTD] and is_list(descriptors) and is_binary(body) do
    buffers = Enum.map(descriptors, &classify(&1, body))

    if Enum.any?(buffers, &match?({:compressed, _, _, _}, &1)) do
      check_size!(buffers, max_size)

      if codec == :ZSTD and not zstd_available?() do
        unsupported("ZSTD body compression (needs the :zstd module of OTP 28 or later)")
      end

      {done, new_body} =
        Enum.reduce(buffers, {[], <<>>}, fn buffer, {done, acc} ->
          start = byte_size(acc)
          acc = append_buffer(buffer, codec, body, acc)
          {[%{offset: start, length: byte_size(acc) - start} | done], pad8(acc)}
        end)

      {Enum.reverse(done), new_body}
    else
      {Enum.map(buffers, &stored_desc/1), body}
    end
  end

  defp decompress_buffers(codec, _descriptors, _body, _max_size) do
    unsupported("body compression codec #{inspect(codec)}")
  end

  defp check_size!(_buffers, :infinity), do: :ok

  defp check_size!(buffers, max_size) do
    total =
      Enum.reduce(buffers, 0, fn
        :empty, sum -> sum
        {:stored, _offset, length}, sum -> sum + length
        {:compressed, _offset, _length, size}, sum -> sum + size
      end)

    if total > max_size do
      unsupported(
        "a message body of #{total} bytes once decompressed, which exceeds the decoder's " <>
          ":max_message_size of #{max_size} bytes"
      )
    end
  end

  defp classify(%{length: 0}, _body), do: :empty

  defp classify(%{offset: offset, length: length}, body)
       when is_integer(offset) and is_integer(length) and offset >= 0 and length >= 8 and
              offset + length <= byte_size(body) do
    case binary_part(body, offset, 8) do
      <<-1::64-signed-little>> ->
        {:stored, offset + 8, length - 8}

      <<size::64-signed-little>> when size >= 0 ->
        {:compressed, offset + 8, length - 8, size}

      <<size::64-signed-little>> ->
        malformed("compressed buffer declares uncompressed length #{size}")
    end
  end

  defp classify(desc, body) do
    malformed(
      "compressed buffer #{inspect(desc)} has no room for its length prefix " <>
        "or lies outside the #{byte_size(body)}-byte body"
    )
  end

  defp stored_desc(:empty), do: %{offset: 0, length: 0}
  defp stored_desc({:stored, offset, length}), do: %{offset: offset, length: length}

  defp append_buffer(:empty, _codec, _body, acc), do: acc

  defp append_buffer({:stored, offset, length}, _codec, body, acc) do
    <<acc::binary, binary_part(body, offset, length)::binary>>
  end

  defp append_buffer({:compressed, offset, length, size}, codec, body, acc) do
    limit = byte_size(acc) + size
    acc = decompress(codec, binary_part(body, offset, length), acc, limit, size)

    if byte_size(acc) != limit do
      malformed(
        "compressed buffer declares #{size} uncompressed bytes " <>
          "but holds #{size - (limit - byte_size(acc))}"
      )
    end

    acc
  end

  defp decompress(:LZ4_FRAME, data, _acc, _limit, size)
       when size > byte_size(data) * @lz4_max_ratio do
    malformed(
      "compressed buffer declares #{size} uncompressed bytes, " <>
        "more than #{byte_size(data)} bytes of LZ4 can hold"
    )
  end

  defp decompress(:LZ4_FRAME, data, acc, limit, _size), do: lz4_frames(data, acc, limit)
  defp decompress(:ZSTD, data, acc, limit, _size), do: zstd(data, acc, limit)

  defp pad8(acc) do
    case rem(byte_size(acc), 8) do
      0 -> acc
      r -> <<acc::binary, 0::size((8 - r) * 8)>>
    end
  end

  ## ---------------------------------------------------------------------
  ## ZSTD (OTP 28+)
  ## ---------------------------------------------------------------------

  @doc """
  Decompresses ZSTD `data`, appending the result to `acc`.

  Raises `Arrow.DecodeError` (kind `:malformed`) on corrupt input or as
  soon as `acc` would grow past `limit` bytes. Truncated input is not an
  error here: it yields fewer bytes, which the caller notices. Only
  callable when `zstd_available?/0` is true.
  """
  @spec zstd(binary(), binary(), non_neg_integer()) :: binary()
  def zstd(data, acc, limit) when is_binary(data) and is_binary(acc) do
    {:ok, ctx} = :zstd.context(:decompress)

    try do
      zstd_stream(ctx, data, acc, limit)
    rescue
      e in [ErlangError, ArgumentError] -> malformed("ZSTD: " <> Exception.message(e))
    after
      :zstd.close(ctx)
    end
  end

  # :zstd.stream/2 hands back at most one output chunk (128 KiB) per call,
  # which is what keeps a decompression bomb from being inflated in one go.
  # Once the input is used up it is called with empty input until nothing
  # more comes out, in case output was still pending.
  defp zstd_stream(ctx, data, acc, limit) do
    case :zstd.stream(ctx, data) do
      {:continue, rest, out} -> zstd_stream(ctx, rest, zstd_append(acc, out, limit), limit)
      {_, <<>>} -> acc
      {_, out} -> zstd_stream(ctx, <<>>, zstd_append(acc, out, limit), limit)
    end
  end

  defp zstd_append(acc, out, limit) when byte_size(acc) + byte_size(out) <= limit,
    do: <<acc::binary, out::binary>>

  defp zstd_append(_acc, _out, _limit), do: too_long()

  ## ---------------------------------------------------------------------
  ## LZ4 frame format
  ## ---------------------------------------------------------------------

  @doc """
  Decodes the LZ4 frame(s) in `data`, appending the content to `acc`.

  `limit` is the largest size `acc` may reach. Raises `Arrow.DecodeError`
  on malformed input or when the content would exceed `limit`.
  """
  @spec lz4_frames(binary(), binary(), non_neg_integer()) :: binary()
  def lz4_frames(<<>>, acc, _limit), do: acc

  def lz4_frames(<<@lz4_magic::32-little, flg, bd, rest::binary>>, acc, limit)
      when flg >>> 6 == 1 and (flg &&& 0x02) == 0 and (bd &&& 0x8F) == 0 and bd >= 0x40 do
    if (flg &&& 0x01) != 0, do: unsupported("LZ4 frame that requires a dictionary")

    size_len = if (flg &&& 0x08) == 0, do: 0, else: 8

    case rest do
      <<desc::binary-size(^size_len), hc, rest::binary>> ->
        if hc != (xxh32(<<flg, bd, desc::binary>>) >>> 8 &&& 0xFF) do
          malformed("LZ4 frame header checksum mismatch")
        end

        frame = %{
          start: byte_size(acc),
          flg: flg,
          block_max: 1 <<< (8 + 2 * (bd >>> 4)),
          content_size: lz4_content_size(desc)
        }

        {rest, acc} = lz4_blocks(rest, acc, limit, frame)
        lz4_frames(rest, acc, limit)

      _ ->
        truncated()
    end
  end

  # Skippable frame: user data, carries no content.
  def lz4_frames(<<magic::32-little, size::32-little, rest::binary>>, acc, limit)
      when magic >>> 4 == 0x184D2A5 do
    case rest do
      <<_::binary-size(^size), rest::binary>> -> lz4_frames(rest, acc, limit)
      _ -> truncated()
    end
  end

  def lz4_frames(<<@lz4_legacy_magic::32-little, _::binary>>, _acc, _limit),
    do: unsupported("legacy LZ4 frame format")

  def lz4_frames(<<@lz4_magic::32-little, _, _, _::binary>>, _acc, _limit),
    do: malformed("invalid LZ4 frame descriptor")

  def lz4_frames(data, _acc, _limit) when byte_size(data) < 8, do: truncated()
  def lz4_frames(_data, _acc, _limit), do: malformed("not an LZ4 frame (bad magic number)")

  defp lz4_content_size(<<>>), do: nil
  defp lz4_content_size(<<size::64-little>>), do: size

  # EndMark, then the optional content checksum.
  defp lz4_blocks(<<0::32, rest::binary>>, acc, _limit, frame) do
    content_size = byte_size(acc) - frame.start

    if frame.content_size not in [nil, content_size] do
      malformed("LZ4 frame content size mismatch")
    end

    if (frame.flg &&& 0x04) == 0 do
      {rest, acc}
    else
      lz4_content_checksum(rest, acc, frame.start, content_size)
    end
  end

  defp lz4_blocks(<<word::32-little, rest::binary>>, acc, limit, frame) do
    size = word &&& 0x7FFFFFFF
    sum_len = if (frame.flg &&& 0x10) == 0, do: 0, else: 4

    if size > frame.block_max, do: malformed("LZ4 block larger than the frame's block size")

    case rest do
      <<block::binary-size(^size), sum::binary-size(^sum_len), rest::binary>> ->
        if sum_len == 4 and sum != <<xxh32(block)::32-little>> do
          malformed("LZ4 block checksum mismatch")
        end

        lz4_blocks(rest, lz4_block(word >>> 31, block, acc, limit, frame), limit, frame)

      _ ->
        truncated()
    end
  end

  defp lz4_blocks(_data, _acc, _limit, _frame), do: truncated()

  defp lz4_content_checksum(<<sum::32-little, rest::binary>>, acc, start, size) do
    if sum != xxh32(binary_part(acc, start, size)) do
      malformed("LZ4 content checksum mismatch")
    end

    {rest, acc}
  end

  defp lz4_content_checksum(_data, _acc, _start, _size), do: truncated()

  # Stored block.
  defp lz4_block(1, block, acc, limit, _frame) do
    if byte_size(acc) + byte_size(block) > limit, do: too_long()
    <<acc::binary, block::binary>>
  end

  # Compressed block. Matches may reach back to the start of the frame when
  # blocks are linked, and only to the start of the block otherwise; a block
  # never decodes to more than the frame's block size.
  defp lz4_block(0, block, acc, limit, frame) do
    pos = byte_size(acc)
    floor = if (frame.flg &&& 0x20) == 0, do: frame.start, else: pos
    lz4_sequence(block, acc, floor, min(limit, pos + frame.block_max))
  end

  ## ---------------------------------------------------------------------
  ## LZ4 block format
  ## ---------------------------------------------------------------------

  # A sequence is a token (literal length, match length), the literals, and
  # a match (offset back into the output, length). The last sequence of a
  # block stops after its literals.
  defp lz4_sequence(<<15::4, ml::4, rest::binary>>, acc, floor, limit) do
    {lit_len, rest} = lz4_length(rest, 15)
    lz4_literals(rest, lit_len, ml, acc, floor, limit)
  end

  defp lz4_sequence(<<lit_len::4, ml::4, rest::binary>>, acc, floor, limit) do
    lz4_literals(rest, lit_len, ml, acc, floor, limit)
  end

  defp lz4_sequence(<<>>, _acc, _floor, _limit),
    do: malformed("LZ4 block ends without a final literal run")

  defp lz4_literals(data, lit_len, ml, acc, floor, limit) do
    if byte_size(acc) + lit_len > limit, do: too_long()

    case data do
      <<literals::binary-size(^lit_len)>> ->
        <<acc::binary, literals::binary>>

      <<literals::binary-size(^lit_len), offset::16-little, rest::binary>> ->
        lz4_match(rest, ml, offset, <<acc::binary, literals::binary>>, floor, limit)

      _ ->
        truncated()
    end
  end

  defp lz4_match(data, 15, offset, acc, floor, limit) do
    {match_len, rest} = lz4_length(data, 19)
    lz4_sequence(rest, lz4_copy(acc, offset, match_len, floor, limit), floor, limit)
  end

  defp lz4_match(data, ml, offset, acc, floor, limit) do
    lz4_sequence(data, lz4_copy(acc, offset, ml + 4, floor, limit), floor, limit)
  end

  defp lz4_length(<<255, rest::binary>>, len), do: lz4_length(rest, len + 255)
  defp lz4_length(<<byte, rest::binary>>, len), do: {len + byte, rest}
  defp lz4_length(<<>>, _len), do: truncated()

  # Copies `len` bytes starting `offset` bytes back from the end of `acc`.
  # When offset < len the match overlaps the bytes it produces, i.e. it
  # repeats the last `offset` bytes.
  defp lz4_copy(acc, offset, len, floor, limit) do
    size = byte_size(acc)

    cond do
      offset == 0 or size - offset < floor ->
        malformed("LZ4 match offset #{offset} reaches outside the decoded data")

      size + len > limit ->
        too_long()

      offset >= len ->
        <<acc::binary, binary_part(acc, size - offset, len)::binary>>

      true ->
        pattern = binary_part(acc, size - offset, offset)

        <<acc::binary, :binary.copy(pattern, div(len, offset))::binary,
          binary_part(pattern, 0, rem(len, offset))::binary>>
    end
  end

  ## ---------------------------------------------------------------------
  ## Encode: buffers
  ## ---------------------------------------------------------------------

  @typedoc """
  A codec for `compress_body/3`: the lower-case names or the atoms of the
  FlatBuffers `CompressionType` enum.
  """
  @type codec :: :lz4_frame | :zstd | :LZ4_FRAME | :ZSTD

  @doc """
  Compresses the buffers of an IPC message body (`BodyCompressionMethod.BUFFER`).

  `buffers` are the uncompressed buffers in body order, each a binary or
  iodata. Returns `{descriptors, body, body_length}`: one
  `%{offset:, length:}` per buffer (the length is unpadded: prefix plus
  data), the body as iodata with every buffer padded to 8 bytes, and the
  body's length in bytes.

  A zero-length buffer is written as nothing at all (length 0). A buffer
  that compression does not make smaller is stored: prefix -1 followed by
  the buffer as given, by reference.

  Options: `:level`, the ZSTD compression level (an integer; default: the
  library's own default). LZ4 has no levels and ignores it.

  Raises `ArgumentError` for an unknown codec, and for ZSTD on an OTP
  release without the `:zstd` module (before OTP 28).
  """
  @spec compress_body(codec(), [iodata()], keyword()) ::
          {[buffer_desc()], iodata(), non_neg_integer()}
  def compress_body(codec, buffers, opts \\ []) when is_list(buffers) and is_list(opts) do
    sized = Enum.map(buffers, &{&1, IO.iodata_length(&1)})
    compress = compressor(codec, sized, opts)

    {descs, body, total} =
      Enum.reduce(sized, {[], [], 0}, fn
        {_buffer, 0}, {descs, body, off} ->
          {[%{offset: off, length: 0} | descs], body, off}

        {buffer, size}, {descs, body, off} ->
          {prefix, data, length} =
            case compress.(buffer, size) do
              {data, length} when length < size -> {size, data, length}
              _not_smaller -> {-1, buffer, size}
            end

          length = length + 8
          desc = %{offset: off, length: length}
          body = [<<prefix::64-signed-little>>, data | body] |> push_padding(length)
          {[desc | descs], body, off + length + padding8(length)}
      end)

    {Enum.reverse(descs), Enum.reverse(body), total}
  end

  # The body is built in reverse, so a buffer's parts go in back to front.
  defp push_padding([prefix, data | body], length) do
    case padding8(length) do
      0 -> [data, prefix | body]
      pad -> [<<0::size(pad)-unit(8)>>, data, prefix | body]
    end
  end

  defp padding8(length), do: rem(8 - rem(length, 8), 8)

  # A function from a buffer and its size to `{compressed iodata, size}`,
  # or to `:stored` when the buffer is known not to shrink.
  defp compressor(codec, sized, _opts) when codec in [:lz4_frame, :LZ4_FRAME] do
    largest = Enum.reduce(sized, 0, fn {_buffer, size}, max -> max(size, max) end)
    table = lz4_table(largest)

    fn buffer, size ->
      # A frame costs 15 bytes on top of its blocks.
      if size > 15 do
        lz4_frame_blocks(IO.iodata_to_binary(buffer), lz4_block_size(size), table)
      else
        :stored
      end
    end
  end

  defp compressor(codec, _sized, opts) when codec in [:zstd, :ZSTD] do
    if not zstd_available?() do
      raise ArgumentError,
            "ZSTD body compression needs the :zstd module of OTP 28 or later " <>
              "(this is OTP #{System.otp_release()}); use :lz4_frame instead"
    end

    options =
      case Keyword.get(opts, :level) do
        nil ->
          %{}

        level when is_integer(level) ->
          %{compressionLevel: level}

        other ->
          raise ArgumentError, "the ZSTD :level must be an integer, got #{inspect(other)}"
      end

    fn buffer, _size ->
      data = :zstd.compress(buffer, options)
      {data, IO.iodata_length(data)}
    end
  end

  defp compressor(codec, _sized, _opts) do
    raise ArgumentError,
          "unknown body compression codec #{inspect(codec)} (expected :lz4_frame or :zstd)"
  end

  ## ---------------------------------------------------------------------
  ## Encode: LZ4 frame
  ## ---------------------------------------------------------------------

  @doc """
  Compresses `data` into one LZ4 frame: independent blocks, no content
  size, no checksums besides the header's. Returns the frame as iodata
  and its size.

  `block_size` is the frame's block maximum, one of 65536, 262144,
  1048576 and 4194304; by default the smallest one that holds `data` in
  a single block, which keeps a reader's block buffer small while giving
  matches the most room. A block that does not shrink is written as a
  stored block referencing `data`.
  """
  @spec lz4_frame(binary(), pos_integer() | nil) :: {iodata(), pos_integer()}
  def lz4_frame(data, block_size \\ nil) when is_binary(data) do
    block_size = block_size || lz4_block_size(byte_size(data))

    if block_size not in @lz4_block_sizes do
      raise ArgumentError,
            "LZ4 block size must be one of #{inspect(@lz4_block_sizes)}, got #{inspect(block_size)}"
    end

    lz4_frame_blocks(data, block_size, lz4_table(byte_size(data)))
  end

  defp lz4_block_size(size),
    do: Enum.find(@lz4_block_sizes, 4_194_304, &(size <= &1))

  # The match table and the shift that turns a 32-bit hash into a slot.
  # Tables for small inputs are smaller, down to 2^8 slots; inputs without
  # room for a match need none.
  defp lz4_table(size) when size <= @lz4_mf_limit, do: nil

  defp lz4_table(size) do
    bits = lz4_table_bits(size, 8)
    {:atomics.new(1 <<< bits, signed: false), 32 - bits}
  end

  defp lz4_table_bits(size, bits) when bits < @lz4_max_table_bits and 1 <<< bits < size,
    do: lz4_table_bits(size, bits + 1)

  defp lz4_table_bits(_size, bits), do: bits

  defp lz4_frame_blocks(data, block_size, table) do
    flg = 0x60
    bd = (Enum.find_index(@lz4_block_sizes, &(&1 == block_size)) + 4) <<< 4
    header = <<@lz4_magic::32-little, flg, bd, xxh32(<<flg, bd>>) >>> 8 &&& 0xFF>>
    lz4_frame_blocks(data, 0, block_size, table, [header], 7)
  end

  defp lz4_frame_blocks(data, pos, _block_size, _table, acc, size) when pos >= byte_size(data),
    do: {Enum.reverse([<<0::32>> | acc]), size + 4}

  defp lz4_frame_blocks(data, pos, block_size, table, acc, size) do
    len = min(block_size, byte_size(data) - pos)

    case lz4_compress_block(data, pos, len, table) do
      :stored ->
        acc = [binary_part(data, pos, len), <<len ||| 0x80000000::32-little>> | acc]
        lz4_frame_blocks(data, pos + len, block_size, table, acc, size + 4 + len)

      block ->
        len_out = byte_size(block)
        acc = [block, <<len_out::32-little>> | acc]
        lz4_frame_blocks(data, pos + len, block_size, table, acc, size + 4 + len_out)
    end
  end

  ## ---------------------------------------------------------------------
  ## Encode: LZ4 block
  ## ---------------------------------------------------------------------

  # Compresses the `len` bytes of `data` at `start` into one block, or
  # returns :stored when that would not be smaller than the bytes
  # themselves.
  defp lz4_compress_block(_data, _start, len, _table) when len <= @lz4_mf_limit, do: :stored

  defp lz4_compress_block(data, start, len, table),
    do: lz4_scan(data, start, start, 0, start, start + len, table, <<>>)

  # `pos` is the position being tried, `anchor` the start of the pending
  # literals, `floor` and `stop` the bounds of the block. Positions in the
  # table are stored plus one (an empty slot is 0) and are absolute within
  # `data`, so entries left by earlier blocks or buffers fail one of the
  # range checks or the comparison of the four bytes.
  #
  # After every 64 misses in a row the step grows by one, which is what
  # makes incompressible data cheap.
  defp lz4_scan(data, pos, anchor, _misses, floor, stop, _table, acc)
       when pos > stop - @lz4_mf_limit,
       do: lz4_last_literals(data, anchor, floor, stop, acc)

  defp lz4_scan(data, pos, anchor, misses, floor, stop, {slots, shift} = table, acc) do
    <<_::binary-size(^pos), word::32, fifth, _::binary>> = data
    found = :atomics.exchange(slots, lz4_slot(word, fifth, shift), pos + 1) - 1

    if found >= floor and found < pos and pos - found <= @lz4_max_offset and
         lz4_word(data, found) == word do
      # The match may run up to the last five bytes of the block, and
      # backwards into the pending literals (positions skipped by a step
      # larger than one, or whose table slot was overwritten).
      room = stop - @lz4_last_literals - pos - 4

      forward =
        :binary.longest_common_prefix([
          binary_part(data, found + 4, room),
          binary_part(data, pos + 4, room)
        ])

      back = lz4_back(data, pos, found, anchor, floor, 0)
      next = pos + 4 + forward

      acc =
        lz4_put_sequence(acc, data, anchor, pos - back - anchor, pos - found, forward + back)

      # Like the reference compressor, also remember a position inside
      # the match: it gives the following data something closer to find.
      inner = next - 2
      <<_::binary-size(^inner), word::32, fifth, _::binary>> = data
      :atomics.put(slots, lz4_slot(word, fifth, shift), next - 1)

      lz4_scan(data, next, next, 0, floor, stop, table, acc)
    else
      lz4_scan(data, pos + 1 + (misses >>> 6), anchor, misses + 1, floor, stop, table, acc)
    end
  end

  defp lz4_slot(word, fifth, shift),
    do: ((bxor(word, fifth * @lz4_hash_fifth) * @lz4_hash_factor &&& @mask32) >>> shift) + 1

  defp lz4_word(data, pos) do
    <<_::binary-size(^pos), word::32, _::binary>> = data
    word
  end

  defp lz4_back(data, pos, found, anchor, floor, count)
       when pos - count > anchor and found - count > floor do
    if :binary.at(data, pos - count - 1) == :binary.at(data, found - count - 1),
      do: lz4_back(data, pos, found, anchor, floor, count + 1),
      else: count
  end

  defp lz4_back(_data, _pos, _found, _anchor, _floor, count), do: count

  # Appends a sequence: token, literals, offset; `extra` is the match
  # length beyond the minimum of four. Lengths of 15 and more continue in
  # extension bytes.
  defp lz4_put_sequence(acc, data, anchor, literals, offset, extra)
       when literals < 15 and extra < 15 do
    <<acc::binary, literals::4, extra::4, binary_part(data, anchor, literals)::binary,
      offset::16-little>>
  end

  defp lz4_put_sequence(acc, data, anchor, literals, offset, extra) do
    <<acc::binary, min(literals, 15)::4, min(extra, 15)::4, lz4_length_bytes(literals)::binary,
      binary_part(data, anchor, literals)::binary, offset::16-little,
      lz4_length_bytes(extra)::binary>>
  end

  # The block ends with a sequence of literals only. This is also where a
  # block that did not shrink is given up, before its literals are copied.
  defp lz4_last_literals(data, anchor, floor, stop, acc) do
    literals = stop - anchor
    size = byte_size(acc) + 1 + lz4_length_size(literals) + literals

    if size < stop - floor do
      <<acc::binary, min(literals, 15)::4, 0::4, lz4_length_bytes(literals)::binary,
        binary_part(data, anchor, literals)::binary>>
    else
      :stored
    end
  end

  defp lz4_length_size(length) when length < 15, do: 0
  defp lz4_length_size(length), do: div(length - 15, 255) + 1

  defp lz4_length_bytes(length) when length < 15, do: <<>>
  defp lz4_length_bytes(length) when length < 270, do: <<length - 15>>

  defp lz4_length_bytes(length) do
    rest = length - 15
    <<:binary.copy(<<255>>, div(rest, 255))::binary, rem(rest, 255)>>
  end

  ## ---------------------------------------------------------------------
  ## xxHash32 (LZ4 frame checksums)
  ## ---------------------------------------------------------------------

  @doc """
  xxHash32 of `data` with the given seed.
  """
  @spec xxh32(binary(), non_neg_integer()) :: non_neg_integer()
  def xxh32(data, seed \\ 0) when is_binary(data) do
    {h, tail} =
      if byte_size(data) >= 16 do
        xxh32_stripes(
          data,
          seed + @prime1 + @prime2 &&& @mask32,
          seed + @prime2 &&& @mask32,
          seed,
          seed - @prime1 &&& @mask32
        )
      else
        {seed + @prime5, data}
      end

    xxh32_tail(tail, h + byte_size(data) &&& @mask32)
  end

  defp xxh32_stripes(
         <<a::32-little, b::32-little, c::32-little, d::32-little, rest::binary>>,
         v1,
         v2,
         v3,
         v4
       ) do
    xxh32_stripes(
      rest,
      xxh32_round(v1, a),
      xxh32_round(v2, b),
      xxh32_round(v3, c),
      xxh32_round(v4, d)
    )
  end

  defp xxh32_stripes(tail, v1, v2, v3, v4) do
    {rotl32(v1, 1) + rotl32(v2, 7) + rotl32(v3, 12) + rotl32(v4, 18), tail}
  end

  defp xxh32_round(v, input), do: mul32(rotl32(v + mul32(input, @prime2), 13), @prime1)

  defp xxh32_tail(<<k::32-little, rest::binary>>, h),
    do: xxh32_tail(rest, mul32(rotl32(h + mul32(k, @prime3), 17), @prime4))

  defp xxh32_tail(<<byte, rest::binary>>, h),
    do: xxh32_tail(rest, mul32(rotl32(h + byte * @prime5, 11), @prime1))

  defp xxh32_tail(<<>>, h) do
    h = mul32(bxor(h, h >>> 15), @prime2)
    h = mul32(bxor(h, h >>> 13), @prime3)
    bxor(h, h >>> 16)
  end

  defp rotl32(x, r) do
    x = x &&& @mask32
    (x <<< r ||| x >>> (32 - r)) &&& @mask32
  end

  # 32-bit multiply in two 16-bit halves: intermediates stay below 2^49, so
  # a 64-bit VM never leaves small-integer arithmetic.
  defp mul32(x, prime) do
    (((x >>> 16) * prime &&& 0xFFFF) <<< 16) + (x &&& 0xFFFF) * prime &&& @mask32
  end

  ## ---------------------------------------------------------------------
  ## Errors
  ## ---------------------------------------------------------------------

  @spec truncated() :: no_return()
  defp truncated(), do: malformed("truncated LZ4 frame")

  @spec too_long() :: no_return()
  defp too_long(), do: malformed("compressed buffer holds more data than its declared length")

  @spec malformed(String.t()) :: no_return()
  defp malformed(message) do
    raise Arrow.DecodeError, kind: :malformed, message: "malformed: " <> message
  end

  @spec unsupported(String.t()) :: no_return()
  defp unsupported(message) do
    raise Arrow.DecodeError, kind: :unsupported, message: "unsupported: " <> message
  end
end
