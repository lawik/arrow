# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.Ipc.CompressionWriteTest do
  @moduledoc """
  IPC body compression, encode side (`Arrow.Ipc.Compression.compress_body/3`
  and the LZ4 frame writer under it).

  Everything written here is read back by the decoder of the same module,
  which is itself tested against pyarrow and liblz4 output. On top of
  that:

  - a strict LZ4 block parser in this file checks the rules a compressor
    has to keep (end-of-block literals, match offsets, block independence);
  - when the `lz4` and `zstd` command line tools are installed, frames are
    also decoded by them (`:reference_tool` tests, excluded otherwise).

  ZSTD needs OTP 28+; on older releases the ZSTD tests assert the
  `ArgumentError` instead.
  """

  use ExUnit.Case, async: true

  import Bitwise

  alias Arrow.Ipc.Compression

  @zstd Compression.zstd_available?()
  @codecs if @zstd, do: [:lz4_frame, :zstd], else: [:lz4_frame]
  @lz4_cli System.find_executable("lz4")
  @zstd_cli System.find_executable("zstd")

  @kib 1024
  @block_sizes [64 * @kib, 256 * @kib, 1024 * @kib, 4096 * @kib]

  ## ---------------------------------------------------------------------
  ## Helpers
  ## ---------------------------------------------------------------------

  defp fb_codec(codec) when codec in [:lz4_frame, :LZ4_FRAME], do: :LZ4_FRAME
  defp fb_codec(codec) when codec in [:zstd, :ZSTD], do: :ZSTD

  defp pad8(length), do: rem(8 - rem(length, 8), 8)

  # Deterministic pseudo-random bytes (incompressible).
  defp noise(size, seed \\ 1) do
    {bytes, _state} = :rand.bytes_s(size, :rand.seed_s(:exsss, {seed, 2, 3}))
    bytes
  end

  # `size` bytes cycling through `pattern`.
  defp cycle(pattern, size) do
    pattern |> :binary.copy(div(size, byte_size(pattern)) + 1) |> binary_part(0, size)
  end

  # Compresses, checks every invariant of the result, decompresses with
  # the decoder and checks that the buffers come back. Returns the
  # descriptors and the flattened body.
  defp round_trip(codec, buffers, opts \\ []) do
    {descs, body, body_length} = Compression.compress_body(codec, buffers, opts)
    body = IO.iodata_to_binary(body)
    plain = Enum.map(buffers, &IO.iodata_to_binary/1)

    assert byte_size(body) == body_length
    assert rem(body_length, 8) == 0
    assert length(descs) == length(buffers)

    end_offset =
      Enum.zip(descs, plain)
      |> Enum.reduce(0, fn {%{offset: offset, length: length} = desc, data}, expected ->
        assert map_size(desc) == 2
        assert offset == expected
        assert rem(offset, 8) == 0
        size = byte_size(data)

        if size == 0 do
          assert length == 0
        else
          <<prefix::64-signed-little, rest::binary>> = binary_part(body, offset, length)

          # Never larger than the buffer stored as it is.
          assert length <= size + 8

          case prefix do
            -1 -> assert rest == data
            _ -> assert prefix == size and length < size + 8
          end

          padding = binary_part(body, offset + length, pad8(length))
          assert padding == <<0::size(pad8(length))-unit(8)>>
        end

        offset + length + pad8(length)
      end)

    assert end_offset == body_length

    {plain_descs, plain_body} =
      Compression.decompress_body(%{codec: fb_codec(codec), method: :BUFFER}, descs, body)

    assert Enum.map(plain_descs, &binary_part(plain_body, &1.offset, &1.length)) == plain
    {descs, body}
  end

  defp prefix(%{offset: offset}, body) do
    <<prefix::64-signed-little>> = binary_part(body, offset, 8)
    prefix
  end

  # Writes a frame, reads it back with the decoder, returns it flattened.
  defp frame(data, block_size \\ nil) do
    {frame, size} = Compression.lz4_frame(data, block_size)
    frame = IO.iodata_to_binary(frame)
    assert byte_size(frame) == size
    assert Compression.lz4_frames(frame, <<>>, byte_size(data)) == data
    frame
  end

  # Splits a frame written by lz4_frame/2 into its header fields and
  # blocks: `{flg, bd, [{:compressed | :stored, bytes}]}`. Strict: any
  # other layout fails the match.
  defp parse_frame(<<0x184D2204::32-little, flg, bd, hc, rest::binary>>) do
    assert hc == (Compression.xxh32(<<flg, bd>>) >>> 8 &&& 0xFF)
    {flg, bd, parse_blocks(rest)}
  end

  defp parse_blocks(<<0::32>>), do: []

  defp parse_blocks(<<word::32-little, rest::binary>>) do
    size = word &&& 0x7FFFFFFF
    <<block::binary-size(^size), rest::binary>> = rest
    kind = if word >>> 31 == 1, do: :stored, else: :compressed
    [{kind, block} | parse_blocks(rest)]
  end

  # Decodes one compressed block on its own, enforcing what the LZ4 block
  # format asks of a compressor: offsets within the block and at most
  # 65535, the block ends in a run of at least 5 literals, and the last
  # match starts at least 12 bytes before the end. Returns the content.
  defp strict_block(block) do
    {out, last_match_start, last_literals} = strict_sequences(block, <<>>, nil)

    if last_match_start do
      assert last_literals >= 5
      assert byte_size(out) - last_match_start >= 12
    end

    out
  end

  defp strict_sequences(<<lit::4, ml::4, rest::binary>>, out, last_match_start) do
    {lit, rest} = if lit == 15, do: strict_length(rest, 15), else: {lit, rest}
    <<literals::binary-size(^lit), rest::binary>> = rest
    out = out <> literals

    case rest do
      <<>> ->
        assert ml == 0
        {out, last_match_start, lit}

      <<offset::16-little, rest::binary>> ->
        {ml, rest} = if ml == 15, do: strict_length(rest, 15), else: {ml, rest}
        length = ml + 4
        assert offset >= 1 and offset <= byte_size(out)
        start = byte_size(out)
        strict_sequences(rest, strict_copy(out, offset, length), start)
    end
  end

  defp strict_length(<<255, rest::binary>>, length), do: strict_length(rest, length + 255)
  defp strict_length(<<byte, rest::binary>>, length), do: {length + byte, rest}

  defp strict_copy(out, _offset, 0), do: out

  defp strict_copy(out, offset, length) do
    take = min(offset, length)
    chunk = binary_part(out, byte_size(out) - offset, take)
    strict_copy(out <> chunk, offset, length - take)
  end

  # Checks a whole frame with the strict parser.
  defp strict_frame(frame, data, block_size) do
    {flg, bd, blocks} = parse_frame(frame)
    # Version 01, independent blocks; no block or content checksum, no
    # content size, no dictionary id.
    assert flg == 0x60
    assert 1 <<< (8 + 2 * (bd >>> 4)) == block_size
    assert (bd &&& 0x8F) == 0

    contents =
      Enum.map(blocks, fn
        {:stored, bytes} ->
          bytes

        {:compressed, bytes} ->
          content = strict_block(bytes)
          assert byte_size(bytes) < byte_size(content)
          content
      end)

    assert Enum.all?(contents, &(byte_size(&1) <= block_size))
    # Every block but the last is full.
    assert contents |> Enum.drop(-1) |> Enum.all?(&(byte_size(&1) == block_size))
    assert IO.iodata_to_binary(contents) == data
    blocks
  end

  defp tmp_file(context, name, content) do
    path = Path.join(context.tmp_dir, name)
    File.write!(path, content)
    path
  end

  # A random buffer with structure a compressor can and cannot use.
  defp random_buffer(state) do
    {kind, state} = :rand.uniform_s(8, state)
    {size, state} = :rand.uniform_s(3000, state)

    case kind do
      1 ->
        {<<>>, state}

      2 ->
        :rand.bytes_s(rem(size, 40), state)

      3 ->
        :rand.bytes_s(size, state)

      4 ->
        {byte, state} = :rand.uniform_s(256, state)
        {:binary.copy(<<byte - 1>>, size), state}

      5 ->
        {period, state} = :rand.uniform_s(70, state)
        {pattern, state} = :rand.bytes_s(period, state)
        {cycle(pattern, size), state}

      6 ->
        # Small values in fixed-width slots, like most integer columns.
        Enum.reduce(1..div(size, 4)//1, {<<>>, state}, fn _, {acc, state} ->
          {value, state} = :rand.uniform_s(20, state)
          {<<acc::binary, value::32-little>>, state}
        end)

      _ ->
        # A mix of runs, noise and repeats of earlier content.
        Enum.reduce(1..12, {<<>>, state}, fn _, {acc, state} ->
          {choice, state} = :rand.uniform_s(3, state)
          {n, state} = :rand.uniform_s(200, state)

          case choice do
            1 ->
              {bytes, state} = :rand.bytes_s(n, state)
              {acc <> bytes, state}

            2 ->
              {acc <> :binary.copy(<<n>>, n), state}

            3 when acc == <<>> ->
              {acc, state}

            3 ->
              {at, state} = :rand.uniform_s(byte_size(acc), state)
              {acc <> binary_part(acc, at - 1, min(n, byte_size(acc) - at + 1)), state}
          end
        end)
    end
  end

  ## ---------------------------------------------------------------------
  ## compress_body/3: shapes
  ## ---------------------------------------------------------------------

  for codec <- @codecs do
    describe "compress_body/3 with #{inspect(codec)}" do
      @describetag codec: codec

      test "no buffers", %{codec: codec} do
        assert Compression.compress_body(codec, []) == {[], [], 0}
      end

      test "empty buffers take no room at all", %{codec: codec} do
        {descs, body} = round_trip(codec, [<<>>, [], [<<>>, [<<>>]]])
        assert descs == List.duplicate(%{offset: 0, length: 0}, 3)
        assert body == <<>>

        {descs, _body} = round_trip(codec, [<<>>, cycle("abc", 1000), <<>>, <<1, 2, 3>>, <<>>])
        assert [%{offset: 0, length: 0}, first, %{length: 0}, %{length: 11}, %{length: 0}] = descs
        assert Enum.at(descs, 2).offset == first.length + pad8(first.length)
        assert List.last(descs).offset == Enum.at(descs, 3).offset + 16
      end

      test "buffers too small to shrink are stored", %{codec: codec} do
        for size <- 1..40 do
          data = binary_part(noise(64, size), 0, size)
          {[desc], body} = round_trip(codec, [data])
          assert desc == %{offset: 0, length: size + 8}
          assert prefix(desc, body) == -1
        end
      end

      test "short runs: stored until compression wins", %{codec: codec} do
        for size <- 1..300 do
          round_trip(codec, [:binary.copy(<<7>>, size)])
        end
      end

      test "compressible buffers shrink", %{codec: codec} do
        data = cycle("the quick brown fox jumps over the lazy dog ", 10_000)
        {[desc], body} = round_trip(codec, [data])
        assert prefix(desc, body) == 10_000
        assert desc.length < 500
      end

      test "incompressible buffers are stored, by reference", %{codec: codec} do
        data = noise(100_000)
        {[desc], body, 100_008} = Compression.compress_body(codec, [data])
        assert desc == %{offset: 0, length: 100_008}
        assert [<<-1::64-signed-little>>, stored] = body
        assert :erts_debug.same(stored, data)
        round_trip(codec, [data])
      end

      test "stored iodata is passed through as given", %{codec: codec} do
        iodata = [noise(500, 1), [noise(13, 2) | noise(700, 3)]]
        {[desc], body, 1224} = Compression.compress_body(codec, [iodata])
        assert desc == %{offset: 0, length: 1221}
        assert [<<-1::64-signed-little>>, stored, <<0, 0, 0>>] = body
        assert :erts_debug.same(stored, iodata)
        round_trip(codec, [iodata])
      end

      test "iodata buffers compress like their binary", %{codec: codec} do
        data = cycle("0123456789abcdef-", 50_000)
        <<a::binary-size(7), b::binary-size(20_000), c::binary>> = data
        iodata = [a, [b, [], <<>>] | c]

        {descs, body} = round_trip(codec, [iodata, data])
        [one, two] = Enum.map(descs, &binary_part(body, &1.offset, &1.length))
        assert one == two
      end

      test "a mix of buffers keeps order, offsets and padding", %{codec: codec} do
        buffers = [
          <<0xFF, 0x0F>>,
          cycle(<<1, 0, 0, 0, 2, 0, 0, 0, 3, 0, 0, 0>>, 4000),
          <<>>,
          noise(4097),
          :binary.copy(<<0>>, 65_536),
          [cycle("ab", 333), "tail"],
          <<1>>,
          noise(9),
          cycle("xyz", 100_003)
        ]

        {descs, body} = round_trip(codec, buffers)
        prefixes = for desc <- descs, desc.length > 0, do: prefix(desc, body)
        assert prefixes == [-1, 4000, -1, 65_536, 337, -1, -1, 100_003]
      end

      test "the FlatBuffers codec atoms work too", %{codec: codec} do
        buffers = [cycle("hello ", 999), <<>>, noise(77)]

        assert Compression.compress_body(fb_codec(codec), buffers) ==
                 Compression.compress_body(codec, buffers)

        round_trip(fb_codec(codec), buffers)
      end

      test "random buffers round-trip", %{codec: codec} do
        Enum.reduce(1..150, :rand.seed_s(:exsss, {11, 22, 33}), fn _, state ->
          {count, state} = :rand.uniform_s(6, state)

          {buffers, state} =
            Enum.map_reduce(1..count, state, fn _, state -> random_buffer(state) end)

          round_trip(codec, buffers)
          state
        end)
      end

      test "buffers around the LZ4 block sizes", %{codec: codec} do
        pattern = noise(997, 5)

        for block <- [64 * @kib, 256 * @kib], delta <- [-1, 0, 1, 12, 13] do
          {[desc], body} = round_trip(codec, [cycle(pattern, block + delta)])
          assert prefix(desc, body) == block + delta
        end
      end

      test "a buffer of several 4 MiB blocks", %{codec: codec} do
        data = [cycle(noise(4099, 9), 4096 * @kib - 3), cycle("abcdefg", 4096 * @kib + 10), "end"]
        {[desc], body} = round_trip(codec, [data])
        assert prefix(desc, body) == 8192 * @kib + 10
        assert desc.length < 200 * @kib
      end
    end
  end

  ## ---------------------------------------------------------------------
  ## compress_body/3: codecs and options
  ## ---------------------------------------------------------------------

  describe "compress_body/3 codecs" do
    test "an unknown codec raises ArgumentError" do
      for codec <- [:gzip, :LZ4, nil, "zstd"] do
        e = assert_raise ArgumentError, fn -> Compression.compress_body(codec, [<<1>>]) end
        assert e.message =~ "unknown body compression codec #{inspect(codec)}"
      end
    end

    if @zstd do
      test "ZSTD writes ZSTD frames, at the level asked for" do
        data = cycle("a moderately repetitive line of text, 0123456789\n", 200_000)
        varied = for i <- 1..40_000, into: <<>>, do: <<rem(i * i, 251), rem(i, 7), 0, 0>>

        {[desc], body} = round_trip(:zstd, [data])
        assert <<_prefix::64, 0xFD2FB528::32-little, _::binary>> = binary_part(body, 0, 12)
        assert desc.length < 1000

        sizes =
          for level <- [1, 3, 19] do
            {[desc], _body} = round_trip(:zstd, [varied], level: level)
            desc.length
          end

        assert length(Enum.uniq(sizes)) == 3
        assert List.last(sizes) < hd(sizes)

        {[default], _body} = round_trip(:zstd, [varied])
        assert default.length == Enum.at(sizes, 1)
      end

      test "the ZSTD level must be an integer" do
        e =
          assert_raise ArgumentError, fn -> Compression.compress_body(:zstd, [], level: :max) end

        assert e.message =~ ":level"
      end
    else
      test "ZSTD raises ArgumentError without the :zstd module" do
        for codec <- [:zstd, :ZSTD] do
          e =
            assert_raise ArgumentError, fn -> Compression.compress_body(codec, [<<1, 2, 3>>]) end

          assert e.message =~ "OTP 28"
        end
      end
    end

    test "LZ4 ignores the level" do
      data = cycle("abc", 5000)

      assert Compression.compress_body(:lz4_frame, [data], level: 9) ==
               Compression.compress_body(:lz4_frame, [data])
    end

    test "the match table is shared by the buffers of a call without leaking between them" do
      # The second buffer repeats the first, at the same positions, but a
      # block may only refer to itself: each must come out exactly as it
      # does alone, and so must buffers that follow unrelated ones.
      a = cycle(noise(700, 4), 30_000)
      b = noise(30_000, 8)
      c = binary_part(a, 0, 20_000) <> cycle("xy", 5000)

      {descs, body} = round_trip(:lz4_frame, [a, a, b, c, a])
      [a1, a2, _b, c1, a3] = Enum.map(descs, &binary_part(body, &1.offset, &1.length))
      assert a1 == a2 and a2 == a3

      alone = fn data ->
        {[desc], body} = round_trip(:lz4_frame, [data])
        binary_part(body, 0, desc.length)
      end

      assert a1 == alone.(a)
      assert byte_size(c1) == byte_size(alone.(c))
    end
  end

  ## ---------------------------------------------------------------------
  ## LZ4 frames
  ## ---------------------------------------------------------------------

  describe "lz4_frame/2" do
    test "writes the frame header of a plain, block-independent frame" do
      # Magic, FLG (version 1, independent blocks), BD (64 KiB), header
      # checksum; then the blocks and the EndMark.
      frame = frame(:binary.copy("a", 100))
      assert <<0x04, 0x22, 0x4D, 0x18, 0x60, 0x40, 0x82, _::binary>> = frame
      assert binary_part(frame, byte_size(frame), -4) == <<0, 0, 0, 0>>

      for {block_size, bd, hc} <-
            Enum.zip([@block_sizes, [0x40, 0x50, 0x60, 0x70], [0x82, 0xFB, 0x51, 0x73]]) do
        assert <<0x184D2204::32-little, 0x60, ^bd, ^hc, _::binary>> = frame("abc", block_size)
      end
    end

    test "picks the smallest block size that holds the data" do
      sizes = [1, 64 * @kib, 64 * @kib + 1, 256 * @kib, 256 * @kib + 1, 1024 * @kib + 1]
      expected = [0x40, 0x40, 0x50, 0x50, 0x60, 0x70]

      for {size, bd} <- Enum.zip(sizes, expected) do
        {[_magic_flg_bd = <<_::40, ^bd, _hc>> | _], _size} =
          Compression.lz4_frame(:binary.copy(<<0>>, size))
      end
    end

    test "rejects other block sizes" do
      for block_size <- [0, 1024, 65_535, 8192 * @kib, :max] do
        assert_raise ArgumentError, fn -> Compression.lz4_frame("abc", block_size) end
      end
    end

    test "empty and tiny inputs" do
      assert frame(<<>>) == <<0x184D2204::32-little, 0x60, 0x40, 0x82, 0::32>>

      for size <- 1..12 do
        data = :binary.copy(<<0>>, size)
        assert [{:stored, ^data}] = strict_frame(frame(data), data, 64 * @kib)
      end

      # 13 bytes is the shortest block that can hold a match.
      data = :binary.copy(<<0>>, 13)
      assert [{:compressed, block}] = strict_frame(frame(data), data, 64 * @kib)
      assert byte_size(block) < 13
    end

    test "keeps the end-of-block rules at every length" do
      for pattern <- [<<0>>, "ab", "abc", "abcdefg", noise(13), noise(40)], size <- 1..200 do
        data = cycle(pattern, size)
        strict_frame(frame(data), data, 64 * @kib)
      end
    end

    test "literal and match lengths around their encoding boundaries" do
      # Token nibbles hold 0..14; 15 continues in bytes that add up, each
      # 255 meaning one more byte follows.
      lengths = [0, 1, 13, 14, 15, 16, 18, 19, 20, 268, 269, 270, 271, 524, 525, 526, 1000]

      for literals <- lengths, match <- lengths do
        data = <<noise(literals, literals + 1)::binary, 0::size(match + 16)-unit(8), "tail">>
        strict_frame(frame(data), data, 64 * @kib)
      end
    end

    test "overlapping matches (runs and short periods)" do
      for period <- [1, 2, 3, 4, 5, 7, 8, 15, 16, 17, 255, 256],
          size <- [50, 1000, 70_000],
          size >= 2 * period + 20 do
        data = cycle(binary_part(noise(256, period), 0, period), size)
        frame = frame(data)
        [{:compressed, block} | _] = strict_frame(frame, data, lz4_block_size(size))
        assert byte_size(block) < period + 20 + div(size, 250)
      end
    end

    test "matches reach back 65535 bytes and no further" do
      chunk = noise(3000, 42)

      for distance <- [65_534, 65_535] do
        data = <<chunk::binary, 0::size(distance - 3000)-unit(8), chunk::binary>>
        [{:compressed, block}] = strict_frame(frame(data), data, 256 * @kib)
        assert byte_size(block) < 3600
      end

      # One byte further the second copy is out of reach.
      data = <<chunk::binary, 0::size(65_536 - 3000)-unit(8), chunk::binary>>
      [{:compressed, block}] = strict_frame(frame(data), data, 256 * @kib)
      assert byte_size(block) > 6000
    end

    test "block boundaries" do
      pattern = noise(1009, 6)

      for delta <- [-13, -12, -1, 0, 1, 5, 12, 13, 100] do
        size = 64 * @kib + delta
        data = cycle(pattern, size)
        blocks = strict_frame(frame(data, 64 * @kib), data, 64 * @kib)
        assert length(blocks) == if(delta > 0, do: 2, else: 1)

        blocks = strict_frame(frame(data), data, lz4_block_size(size))
        assert [{:compressed, _}] = blocks
      end

      data = cycle(pattern, 3 * 64 * @kib)
      assert [_, _, _] = strict_frame(frame(data, 64 * @kib), data, 64 * @kib)
      assert [_] = strict_frame(frame(data, 256 * @kib), data, 256 * @kib)
    end

    test "blocks are independent" do
      # Each block of the same content compresses to the same bytes, and
      # the strict parser decodes every block on its own.
      chunk = cycle(noise(5000, 3), 64 * @kib)
      data = :binary.copy(chunk, 4) <> binary_part(chunk, 0, 1000)

      assert [{:compressed, a}, {:compressed, a}, {:compressed, a}, {:compressed, a}, _last] =
               strict_frame(frame(data, 64 * @kib), data, 64 * @kib)
    end

    test "incompressible blocks are stored, by reference, next to compressed ones" do
      random = noise(64 * @kib, 77)
      text = cycle("compress me ", 64 * @kib)
      data = <<text::binary, random::binary, text::binary, random::binary-size(100)>>

      frame = frame(data, 64 * @kib)

      assert [{:compressed, block}, {:stored, ^random}, {:compressed, block}, {:stored, tail}] =
               strict_frame(frame, data, 64 * @kib)

      assert byte_size(tail) == 100

      {iodata, _size} = Compression.lz4_frame(random)
      assert [_header, <<0x00, 0x00, 0x01, 0x80>>, stored, <<0::32>>] = iodata
      assert stored == random
      assert :binary.referenced_byte_size(stored) == byte_size(random)
    end

    test "typical column data compresses about as well as the reference compressor" do
      # Sizes liblz4 1.9.4 produces for the same bytes (independent 64 KiB
      # blocks) are within a few percent of these bounds.
      small_ints = for i <- 1..10_000, into: <<>>, do: <<rem(i * 7919, 100)::32-little>>
      {_frame, size} = Compression.lz4_frame(small_ints)
      assert size < 2000

      text = for i <- 1..2000, into: <<>>, do: "sensor-#{rem(i * 31, 17)} status=OK t=#{i}\n"
      {_frame, size} = Compression.lz4_frame(text)
      assert size < div(byte_size(text), 2)
    end

    test "random data round-trips with every block size" do
      Enum.reduce(1..60, :rand.seed_s(:exsss, {5, 6, 7}), fn i, state ->
        {parts, state} = Enum.map_reduce(1..30, state, fn _, state -> random_buffer(state) end)
        data = IO.iodata_to_binary(parts)
        block_size = Enum.at(@block_sizes, rem(i, 4))
        strict_frame(frame(data, block_size), data, block_size)
        state
      end)
    end

    test "is linear in the input size" do
      # Worst cases for a hash-chain-free matcher are still one pass: the
      # check is only that a 16 times larger input takes nowhere near 256
      # times the work (in reductions, so that a loaded machine does not
      # matter).
      data = fn size ->
        for i <- 1..div(size, 4), into: <<>>, do: <<rem(i * i, 50)::32-little>>
      end

      small = data.(64 * @kib)
      large = data.(1024 * @kib)

      cost = fn input ->
        :erlang.garbage_collect()
        {:reductions, before} = Process.info(self(), :reductions)
        Compression.lz4_frame(input)
        {:reductions, after_} = Process.info(self(), :reductions)
        after_ - before
      end

      {small_cost, large_cost} = {cost.(small), cost.(large)}

      assert large_cost < small_cost * 48,
             "#{small_cost} reductions for 64 KiB, #{large_cost} for 1 MiB"
    end
  end

  defp lz4_block_size(size), do: Enum.find(@block_sizes, &(size <= &1))

  ## ---------------------------------------------------------------------
  ## Reference tools
  ## ---------------------------------------------------------------------

  describe "reference tools" do
    @describetag :tmp_dir

    @tag skip: if(@lz4_cli, do: false, else: "the lz4 command line tool is not installed")
    test "the lz4 tool decodes our frames", context do
      inputs = [
        <<>>,
        "a",
        :binary.copy(<<0>>, 13),
        cycle("abc", 100_000),
        noise(70_000),
        for(i <- 1..50_000, into: <<>>, do: <<rem(i * 7919, 100)::32-little>>),
        <<cycle("text and ", 64 * @kib)::binary, noise(64 * @kib)::binary,
          0::size(300_000)-unit(8)>>
      ]

      for {data, i} <- Enum.with_index(inputs), block_size <- [nil, 64 * @kib, 4096 * @kib] do
        {frame, _size} = Compression.lz4_frame(data, block_size)
        path = tmp_file(context, "frame-#{i}.lz4", frame)
        assert {out, 0} = System.cmd(@lz4_cli, ["-d", "-c", path], stderr_to_stdout: false)
        assert out == data
        assert {_, 0} = System.cmd(@lz4_cli, ["-t", path], stderr_to_stdout: true)
      end
    end

    @tag skip: if(@lz4_cli, do: false, else: "the lz4 command line tool is not installed")
    test "our output is no larger than a few percent over the lz4 tool's", context do
      inputs = [
        cycle("the quick brown fox jumps over the lazy dog. ", 300_000),
        for(i <- 1..60_000, into: <<>>, do: <<rem(i * 7919, 100)::32-little>>),
        for(i <- 1..30_000, into: <<>>, do: <<rem(i * i, 1000)::64-little>>),
        for(i <- 1..8000, into: <<>>, do: "sensor-#{rem(i * 31, 17)} status=OK t=#{i}\n")
      ]

      for {data, i} <- Enum.with_index(inputs) do
        path = tmp_file(context, "plain-#{i}.bin", data)
        # Independent blocks (-BI), 4 MiB (-B7), default (fast) level.
        assert {reference, 0} = System.cmd(@lz4_cli, ["-q", "-1", "-BI", "-B7", "-c", path])
        {_frame, size} = Compression.lz4_frame(data)
        assert size < byte_size(reference) * 1.05
      end
    end

    if @zstd do
      @tag skip: if(@zstd_cli, do: false, else: "the zstd command line tool is not installed")
      test "the zstd tool decodes our ZSTD buffers", context do
        data = cycle("zstd reference check ", 100_000)
        {[desc], body, _length} = Compression.compress_body(:zstd, [data], level: 5)

        <<100_000::64-little, frame::binary>> =
          binary_part(IO.iodata_to_binary(body), 0, desc.length)

        path = tmp_file(context, "buffer.zst", frame)
        assert {^data, 0} = System.cmd(@zstd_cli, ["-d", "-c", path])
      end
    end
  end
end
