# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.Ipc.CompressionTest do
  @moduledoc """
  IPC body decompression (`Arrow.Ipc.Compression`).

  Ground truth comes from three places:

  - pyarrow-written IPC files with LZ4 and ZSTD bodies
    (`test/golden/compressed*.{stream,arrow}`), asserted against values
    recomputed from the formulas in `test/golden/generate.py`;
  - raw LZ4 frames written by the reference liblz4
    (`test/golden/lz4_frames.txt`) for the frame features pyarrow never
    emits: linked blocks, checksums, content size;
  - hand-assembled LZ4 frames for individual block-format cases and for
    hostile input.

  ZSTD needs OTP 28+; on older releases the ZSTD tests assert the
  `:unsupported` error instead.
  """

  use ExUnit.Case, async: true

  import Bitwise

  alias Arrow.Ipc.Compression
  alias Arrow.Ipc.File, as: IpcFile
  alias Arrow.Ipc.{Body, Metadata}
  alias Arrow.Ipc.Stream
  alias Arrow.Logical

  @golden Path.expand("../../golden", __DIR__)
  @zstd Compression.zstd_available?()

  ## ---------------------------------------------------------------------
  ## Helpers
  ## ---------------------------------------------------------------------

  defp golden(name), do: File.read!(Path.join(@golden, name))

  defp decode(name, ".stream"), do: Stream.decode(golden(name <> ".stream"))
  defp decode(name, ".arrow"), do: IpcFile.decode(golden(name <> ".arrow"))

  defp lists(payload) do
    Enum.map(payload.batches, fn batch ->
      Enum.map(batch.columns, &Logical.to_list(&1, payload.dictionaries))
    end)
  end

  # Builds a body out of already-prefixed buffers, each padded to 8 bytes.
  defp body(buffers) do
    {descs, body} =
      Enum.reduce(buffers, {[], <<>>}, fn buffer, {descs, body} ->
        pad = rem(8 - rem(byte_size(buffer), 8), 8)
        desc = %{offset: byte_size(body), length: byte_size(buffer)}
        {[desc | descs], <<body::binary, buffer::binary, 0::size(pad * 8)>>}
      end)

    {Enum.reverse(descs), body}
  end

  defp prefixed(data, uncompressed_length),
    do: <<uncompressed_length::64-signed-little, data::binary>>

  # Decompresses one compressed buffer through the public entry point.
  defp inflate(codec, data, uncompressed_length) do
    {descs, body} = body([prefixed(data, uncompressed_length)])
    {[%{offset: 0, length: ^uncompressed_length}], out} = decompress(codec, descs, body)
    binary_part(out, 0, uncompressed_length)
  end

  defp decompress(codec, descs, body), do: Compression.decompress_body(codec, descs, body)

  defp slices(descs, body), do: Enum.map(descs, &binary_part(body, &1.offset, &1.length))

  defp malformed(fun) do
    e = assert_raise(Arrow.DecodeError, fun)
    assert e.kind == :malformed
    e.message
  end

  defp unsupported(fun) do
    e = assert_raise(Arrow.DecodeError, fun)
    assert e.kind == :unsupported
    e.message
  end

  @mib 1024 * 1024

  # Runs `fun` in a process that the runtime kills when its heap and the
  # binaries it refers to outgrow `bytes`, and returns its result. This
  # is how "does not inflate the bomb" is tested: by what is allocated,
  # which does not depend on how busy the machine is.
  defp within_memory(bytes, fun) do
    parent = self()
    ref = make_ref()

    limit = %{
      size: div(bytes, :erlang.system_info(:wordsize)),
      kill: true,
      error_logger: false,
      include_shared_binaries: true
    }

    {pid, monitor} =
      :erlang.spawn_opt(fn -> send(parent, {ref, fun.()}) end, [:monitor, max_heap_size: limit])

    receive do
      {^ref, result} ->
        Process.demonitor(monitor, [:flush])
        result

      {:DOWN, ^monitor, :process, ^pid, reason} ->
        flunk("outgrew #{bytes} bytes of memory, or failed: #{inspect(reason)}")
    end
  end

  test "within_memory/2 notices a process that allocates more than it may" do
    assert within_memory(@mib, fn -> :ok end) == :ok

    assert_raise ExUnit.AssertionError, ~r/outgrew/, fn ->
      within_memory(8 * @mib, fn ->
        Enum.reduce(1..400, <<>>, fn _, acc -> <<acc::binary, 0::size(@mib)-unit(8)>> end)
      end)
    end
  end

  # Runs `fun` and requires it to either return or raise Arrow.DecodeError.
  defp survives(fun) do
    fun.()
    :ok
  rescue
    Arrow.DecodeError -> :error
  end

  # Hand-assembled LZ4 frame: `blocks` are `{:lz4, bytes}` (compressed) or
  # `{:raw, bytes}` (stored); flg defaults to version 1, independent blocks.
  defp frame(blocks, flg \\ 0x60, bd \\ 0x40) do
    hc = Compression.xxh32(<<flg, bd>>) >>> 8 &&& 0xFF

    blocks =
      for {kind, data} <- blocks, into: <<>> do
        flag = if kind == :raw, do: 0x80000000, else: 0
        <<byte_size(data) ||| flag::32-little, data::binary>>
      end

    <<0x184D2204::32-little, flg, bd, hc, blocks::binary, 0::32>>
  end

  defp lz4(data, uncompressed_length), do: inflate(:LZ4_FRAME, data, uncompressed_length)

  defp lz4_frames_vectors() do
    for line <- String.split(golden("lz4_frames.txt"), "\n", trim: true),
        not String.starts_with?(line, "#") do
      [name, source, base64] = String.split(line, " ")
      {name, source, Base.decode64!(base64)}
    end
  end

  # Same sources as lz4_frames() in generate.py.
  defp source("empty"), do: <<>>

  defp source("text") do
    0..7999
    |> Enum.map_join(&"line #{rem(&1, 50)} of the lz4 test vector\n")
    |> binary_part(0, 200_000)
  end

  defp source("hash") do
    <<>>
    |> Elixir.Stream.iterate(&:crypto.hash(:sha256, &1))
    |> Enum.slice(1, 64)
    |> IO.iodata_to_binary()
  end

  ## ---------------------------------------------------------------------
  ## pyarrow goldens
  ## ---------------------------------------------------------------------

  for ext <- [".stream", ".arrow"] do
    describe "pyarrow-compressed #{ext}" do
      test "tiny LZ4 batch (the formerly rejected golden)" do
        assert {:ok, payload} = decode("compressed", unquote(ext))

        assert lists(payload) == [
                 [[1, 2, nil, 4, 5], ["aaaa", "bbbb", nil, "cccc", "dddd"]]
               ]
      end

      test "LZ4: nullable, string, nested, dictionary and incompressible columns" do
        assert {:ok, payload} = decode("compressed_mixed_lz4", unquote(ext))
        assert lists(payload) == [mixed_batch(0..63), mixed_batch(64..127)]
      end

      test "LZ4: multi-block frames and long overlapping matches" do
        assert {:ok, payload} = decode("compressed_big_lz4", unquote(ext))
        assert lists(payload) == [big_batch()]
      end

      if @zstd do
        test "ZSTD: nullable, string, nested, dictionary and incompressible columns" do
          assert {:ok, payload} = decode("compressed_mixed_zstd", unquote(ext))
          assert lists(payload) == [mixed_batch(0..63), mixed_batch(64..127)]

          # Same logical data as the LZ4 file, down to the buffers.
          assert {:ok, lz4} = decode("compressed_mixed_lz4", unquote(ext))
          assert payload == lz4
        end

        test "ZSTD: large compressible columns" do
          assert {:ok, payload} = decode("compressed_big_zstd", unquote(ext))
          assert lists(payload) == [big_batch()]
        end
      else
        test "ZSTD is reported as unsupported on an OTP without :zstd" do
          for name <- ["compressed_mixed_zstd", "compressed_big_zstd"] do
            assert {:error, %Arrow.DecodeError{kind: :unsupported, message: message}} =
                     decode(name, unquote(ext))

            assert message =~ "ZSTD"
          end
        end
      end
    end
  end

  # Mirrors compressed_mixed() in generate.py.
  defp mixed_batch(rows) do
    [
      Enum.map(rows, &if(rem(&1, 7) == 3, do: nil, else: &1 * 1000)),
      Enum.map(rows, &if(rem(&1, 5) == 0, do: nil, else: "row-#{rem(&1, 10)}")),
      Enum.map(rows, &if(rem(&1, 11) == 0, do: nil, else: Enum.take([&1, &1 + 1], rem(&1, 3)))),
      Enum.map(
        rows,
        &if(rem(&1, 13) == 0, do: nil, else: [&1, String.duplicate("x", rem(&1, 4))])
      ),
      Enum.map(rows, &if(rem(&1, 4) == 0, do: nil, else: Enum.at(["a", "b", "c"], rem(&1, 3)))),
      Enum.map(rows, &:crypto.hash(:sha256, Integer.to_string(&1)))
    ]
  end

  # Mirrors compressed_big() in generate.py.
  defp big_batch() do
    rows = 0..19_999

    [
      Enum.map(rows, &rem(&1, 16)),
      Enum.map(rows, fn _ -> 0 end),
      Enum.map(rows, &(rem(&1, 8) * 0.5))
    ]
  end

  test "the goldens exercise the paths they are meant to" do
    # pyarrow never writes the -1 "stored" length prefix: incompressible
    # buffers (the SHA-256 column) become LZ4 frames with a stored block.
    mixed = golden("compressed_mixed_lz4.stream")
    stored_block = <<0x80000800::32-little, :crypto.hash(:sha256, "0")::binary>>
    assert :binary.match(mixed, stored_block) != :nomatch
    assert :binary.match(mixed, <<-1::64-signed-little>>) == :nomatch

    # compressed_big's 160 000-byte int64 buffer: prefix, then a frame
    # whose first 64 KiB block is followed by further blocks.
    big = golden("compressed_big_lz4.stream")
    {pos, _} = :binary.match(big, <<160_000::64-little, 0x184D2204::32-little>>)

    <<_::binary-size(^pos), _prefix::64, _magic::32, flg, 0x40, _hc, size::32-little,
      rest::binary>> = big

    # Arrow C++ links the blocks of a multi-block frame.
    assert (flg &&& 0x20) == 0
    assert <<_::binary-size(^size), next::32-little, _::binary>> = rest
    assert next != 0
  end

  ## ---------------------------------------------------------------------
  ## Reference liblz4 frames
  ## ---------------------------------------------------------------------

  describe "liblz4-written frames" do
    test "all vectors decode to their source" do
      vectors = lz4_frames_vectors()

      assert Enum.map(vectors, &elem(&1, 0)) == [
               "independent",
               "linked",
               "linked_checksums",
               "hc_4mb",
               "stored_block",
               "stored_block_checksums",
               "empty",
               "empty_checksums"
             ]

      for {name, source, frame} <- vectors do
        expected = source(source)
        assert Compression.lz4_frames(frame, <<>>, byte_size(expected)) == expected, name
        # Appends to whatever is already there, without reaching into it.
        assert Compression.lz4_frames(frame, "prefix", 6 + byte_size(expected)) ==
                 "prefix" <> expected,
               name
      end
    end

    test "the vectors carry the features they are named after" do
      flags =
        Map.new(lz4_frames_vectors(), fn {name, _, <<_::32, flg, _::binary>>} -> {name, flg} end)

      # bit 5: independent blocks, 4: block checksums, 3: content size,
      # 2: content checksum
      assert (flags["independent"] &&& 0x20) != 0
      assert (flags["linked"] &&& 0x20) == 0
      assert (flags["linked_checksums"] &&& 0x3C) == 0x1C
      assert (flags["stored_block_checksums"] &&& 0x1C) == 0x1C
      # (liblz4 leaves a content size of 0 out)
      assert (flags["empty_checksums"] &&& 0x1C) == 0x14
    end

    test "linked blocks really reach into earlier blocks" do
      {_, _, frame} = List.keyfind(lz4_frames_vectors(), "linked", 0)
      <<head::binary-size(5), rest::binary>> = frame
      # The same blocks declared independent must be rejected.
      independent =
        <<head::binary-size(4), 0x60, 0x40, Compression.xxh32(<<0x60, 0x40>>) >>> 8 &&& 0xFF>>

      <<_bd, _hc, blocks::binary>> = rest

      message = malformed(fn -> Compression.lz4_frames(independent <> blocks, <<>>, 200_000) end)
      assert message =~ "offset"
    end

    test "every single-bit flip in a checksummed frame is detected" do
      {_, _, frame} = List.keyfind(lz4_frames_vectors(), "stored_block_checksums", 0)
      expected = source("hash")
      # Thin the 2 KiB of payload out; header and trailer are covered fully.
      positions =
        Enum.filter(
          0..(byte_size(frame) * 8 - 1),
          &(&1 < 400 or &1 > byte_size(frame) * 8 - 100 or rem(&1, 37) == 0)
        )

      for bit <- positions do
        <<head::bitstring-size(^bit), b::1, tail::bitstring>> = frame
        flipped = <<head::bitstring, bxor(b, 1)::1, tail::bitstring>>

        assert_raise Arrow.DecodeError, fn ->
          Compression.lz4_frames(flipped, <<>>, byte_size(expected))
        end
      end
    end
  end

  ## ---------------------------------------------------------------------
  ## Hand-assembled LZ4 blocks and frames
  ## ---------------------------------------------------------------------

  describe "LZ4 block format" do
    test "literals only" do
      assert lz4(frame(lz4: <<0x50, "hello">>), 5) == "hello"
      assert lz4(frame(lz4: <<0x00>>), 0) == ""
    end

    test "literal run with extended length" do
      literals = String.duplicate("z", 15 + 255 + 3)
      assert lz4(frame(lz4: <<0xF0, 255, 3, literals::binary>>), 273) == literals
    end

    test "non-overlapping match" do
      block = <<0x40, "abcd", 4::16-little, 0x10, "!">>
      assert lz4(frame(lz4: block), 9) == "abcdabcd!"
    end

    test "overlapping match, offset divides length" do
      block = <<0x26, "ab", 2::16-little, 0x10, "!">>
      assert lz4(frame(lz4: block), 13) == "ababababab" <> "ab!"
    end

    test "overlapping match, offset does not divide length" do
      block = <<0x33, "abc", 3::16-little, 0x00>>
      assert lz4(frame(lz4: block), 10) == "abcabcabca"
    end

    test "run-length match (offset 1) with extended length" do
      block = <<0x1F, "x", 1::16-little, 255, 10, 0x00>>
      assert lz4(frame(lz4: block), 285) == String.duplicate("x", 285)
    end

    test "match at the largest offset" do
      literals = :binary.copy(<<1, 2, 3, 4, 5>>, 13_107)
      extension = :binary.copy(<<255>>, div(65_535 - 15, 255)) <> <<rem(65_535 - 15, 255)>>
      block = <<0xF4, extension::binary, literals::binary, 65_535::16-little, 0x00>>

      assert lz4(frame([lz4: block], 0x60, 0x50), 65_543) ==
               literals <> binary_part(literals, 0, 8)
    end

    test "offset 0 is rejected" do
      block = <<0x40, "abcd", 0::16-little, 0x00>>
      assert malformed(fn -> lz4(frame(lz4: block), 12) end) =~ "offset 0"
    end

    test "offset before the start of the output is rejected" do
      block = <<0x40, "abcd", 5::16-little, 0x00>>
      assert malformed(fn -> lz4(frame(lz4: block), 12) end) =~ "offset 5"
    end

    test "offsets cannot reach into buffers decoded earlier" do
      # Second buffer's match would land in the first buffer's bytes.
      good = prefixed(frame(lz4: <<0x80, "12345678">>), 8)
      evil = prefixed(frame(lz4: <<0x10, "a", 4::16-little, 0x00>>), 5)
      {descs, body} = body([good, evil])
      assert malformed(fn -> decompress(:LZ4_FRAME, descs, body) end) =~ "offset 4"
    end

    test "a block must end with literals" do
      block = <<0x10, "a", 1::16-little>>
      assert malformed(fn -> lz4(frame(lz4: block), 5) end) =~ "final literal run"
    end

    test "truncated literals, offset and length bytes" do
      for block <- [
            <<0x50, "hell">>,
            <<0x10, "a", 1>>,
            <<0xF0, 255>>,
            <<0x1F, "a", 1::16-little, 255>>
          ] do
        malformed(fn -> lz4(frame(lz4: block), 300) end)
      end
    end
  end

  describe "LZ4 frame format" do
    test "linked blocks may reference earlier blocks, independent ones may not" do
      blocks = [lz4: <<0xA0, "0123456789">>, lz4: <<0x04, 10::16-little, 0x00>>]
      assert lz4(frame(blocks, 0x40), 18) == "012345678901234567"
      assert malformed(fn -> lz4(frame(blocks, 0x60), 18) end) =~ "offset 10"
    end

    test "stored blocks, also as match source of a later linked block" do
      blocks = [raw: "0123456789", lz4: <<0x04, 10::16-little, 0x00>>, raw: "end"]
      assert lz4(frame(blocks, 0x40), 21) == "012345678901234567end"
    end

    test "concatenated and skippable frames" do
      skippable = <<0x184D2A53::32-little, 3::32-little, "abc">>
      data = frame(lz4: <<0x30, "one">>) <> skippable <> frame(raw: "two")
      assert lz4(data, 6) == "onetwo"
      # A match never crosses a frame boundary, linked or not.
      data = frame([raw: "0123"], 0x40) <> frame([lz4: <<0x00, 4::16-little, 0x00>>], 0x40)
      malformed(fn -> lz4(data, 8) end)
    end

    test "content size is verified" do
      header = fn size ->
        desc = <<0x68, 0x40, size::64-little>>
        <<0x184D2204::32-little, desc::binary, Compression.xxh32(desc) >>> 8 &&& 0xFF>>
      end

      blocks = <<5::32-little, 0x40, "abcd", 0::32>>
      assert lz4(header.(4) <> blocks, 4) == "abcd"
      assert malformed(fn -> lz4(header.(5) <> blocks, 4) end) =~ "content size"
    end

    test "header problems" do
      magic = <<0x184D2204::32-little>>
      <<^magic::binary, _flg, _bd, hc, rest::binary>> = good = frame(raw: "abcd")
      assert lz4(good, 4) == "abcd"

      assert malformed(fn -> lz4(<<magic::binary, 0x60, 0x40, hc + 1, rest::binary>>, 4) end) =~
               "header checksum"

      # wrong version, reserved FLG bit, reserved BD bits, block size id < 4
      for {flg, bd} <- [
            {0x20, 0x40},
            {0xA0, 0x40},
            {0x62, 0x40},
            {0x60, 0x41},
            {0x60, 0xC0},
            {0x60, 0x30}
          ] do
        assert malformed(fn -> lz4(frame([raw: "abcd"], flg, bd), 4) end) =~ "descriptor"
      end

      assert malformed(fn -> lz4("not an lz4 frame", 4) end) =~ "magic"
      assert unsupported(fn -> lz4(frame([raw: "abcd"], 0x61), 4) end) =~ "dictionary"
      assert unsupported(fn -> lz4(<<0x184C2102::32-little, 0::64>>, 4) end) =~ "legacy"
    end

    test "blocks larger than the frame's block size are rejected" do
      stored = :binary.copy("a", 65_537)
      assert malformed(fn -> lz4(frame(raw: stored), 65_537) end) =~ "block size"

      assert lz4(frame(raw: binary_part(stored, 0, 65_536)), 65_536) ==
               binary_part(stored, 0, 65_536)

      # A compressed block that would decode to 64 KiB + 1.
      extension = :binary.copy(<<255>>, div(65_517, 255)) <> <<rem(65_517, 255)>>
      block = <<0x1F, "a", 1::16-little, extension::binary, 0x00>>
      malformed(fn -> lz4(frame(lz4: block), 65_537) end)
      assert lz4(frame([lz4: block], 0x60, 0x50), 65_537) == :binary.copy("a", 65_537)
    end
  end

  ## ---------------------------------------------------------------------
  ## decompress_body/3
  ## ---------------------------------------------------------------------

  describe "decompress_body/3" do
    test "nil compression returns descriptors and body untouched" do
      descs = [%{offset: 0, length: 3}]
      assert Compression.decompress_body(nil, descs, "abc") == {descs, "abc"}
    end

    test "accepts the BodyCompression table or a bare codec atom" do
      {descs, body} = body([prefixed(frame(raw: "abcd"), 4)])
      expected = {[%{offset: 0, length: 4}], "abcd" <> <<0, 0, 0, 0>>}

      assert decompress(:LZ4_FRAME, descs, body) == expected

      assert decompress(%{codec: :LZ4_FRAME, method: :BUFFER}, descs, body) == expected
    end

    test "a body larger than max_size once decompressed is refused up front" do
      data = :binary.copy(<<0>>, 1000)
      {descs, body} = body([prefixed(frame(raw: data), 1000), prefixed("stored", -1)])

      assert {[%{length: 1000}, %{length: 6}], _} =
               Compression.decompress_body(:LZ4_FRAME, descs, body, 1006)

      message = unsupported(fn -> Compression.decompress_body(:LZ4_FRAME, descs, body, 1005) end)
      assert message =~ "1006 bytes once decompressed"
      assert message =~ ":max_message_size of 1005"
    end

    test "the decoders apply :max_message_size to the decompressed body" do
      # A few KB of messages that expand to 400 KB of buffers.
      stream = golden("compressed_big_lz4.stream")
      file = golden("compressed_big_lz4.arrow")
      assert byte_size(stream) < 64_000

      for result <- [
            Stream.decode(stream, max_message_size: 64_000),
            IpcFile.decode(file, max_message_size: 64_000),
            with(
              {:ok, [_schema], decoder} <-
                Stream.feed(Stream.decoder(max_message_size: 64_000), stream),
              do: Stream.finish(decoder)
            )
          ] do
        assert {:error, %Arrow.DecodeError{kind: :unsupported, message: message}} = result
        assert message =~ "once decompressed"
      end

      assert {:ok, _} = Stream.decode(stream, max_message_size: 400_000)
      assert {:ok, _} = IpcFile.decode(file, max_message_size: 400_000)

      # A stored message over the limit is refused by the reader as well.
      assert {:error, %Arrow.DecodeError{kind: :unsupported, message: message}} =
               IpcFile.decode(file, max_message_size: 1_000)

      assert message =~ "exceeds the reader's :max_message_size"
    end

    test "unknown codecs and methods are unsupported" do
      {descs, body} = body([prefixed(frame(raw: "abcd"), 4)])

      assert unsupported(fn -> decompress(:SNAPPY, descs, body) end) =~ "codec :SNAPPY"

      assert unsupported(fn -> decompress(%{codec: nil, method: :BUFFER}, descs, body) end) =~
               "codec"

      assert unsupported(fn ->
               decompress(Map.new(codec: :LZ4_FRAME, method: nil), descs, body)
             end) =~ "method"
    end

    test "mix of compressed, stored and empty buffers yields an aligned body" do
      {descs, body} =
        body([
          prefixed(frame(lz4: <<0x33, "abc", 3::16-little, 0x00>>), 10),
          <<>>,
          prefixed("stored!", -1),
          prefixed(frame([]), 0),
          prefixed(frame(raw: "12345678"), 8)
        ])

      {new_descs, new_body} = decompress(:LZ4_FRAME, descs, body)

      assert new_descs == [
               %{offset: 0, length: 10},
               %{offset: 16, length: 0},
               %{offset: 16, length: 7},
               %{offset: 24, length: 0},
               %{offset: 24, length: 8}
             ]

      assert slices(new_descs, new_body) == ["abcabcabca", "", "stored!", "", "12345678"]
      assert byte_size(new_body) == 32
    end

    test "a body without any compressed buffer is returned as is" do
      {descs, body} =
        body([prefixed("stored!", -1), <<>>, prefixed("", -1), prefixed("more", -1)])

      for codec <- [:LZ4_FRAME, :ZSTD] do
        {new_descs, new_body} = decompress(codec, descs, body)
        assert new_body == body
        assert slices(new_descs, new_body) == ["stored!", "", "", "more"]
        assert Enum.at(new_descs, 0) == %{offset: 8, length: 7}
      end
    end

    test "negative lengths other than -1 are rejected" do
      for length <- [-2, -9, -0x8000000000000000] do
        {descs, body} = body([prefixed(frame(raw: "abcd"), length)])
        assert malformed(fn -> decompress(:LZ4_FRAME, descs, body) end) =~ "#{length}"
      end
    end

    test "descriptors outside the body or too short for a prefix are rejected" do
      {_, body} = body([prefixed(frame(raw: "abcd"), 4)])

      for desc <- [
            %{offset: 0, length: 7},
            %{offset: 0, length: byte_size(body) + 1},
            %{offset: byte_size(body), length: 8},
            %{offset: -8, length: 16},
            %{offset: 0, length: -1}
          ] do
        malformed(fn -> decompress(:LZ4_FRAME, [desc], body) end)
      end
    end

    test "declared length must match what the buffer holds" do
      data = frame(raw: "abcdefgh")
      assert lz4(data, 8) == "abcdefgh"
      assert malformed(fn -> lz4(data, 7) end) =~ "more data than its declared length"
      assert malformed(fn -> lz4(data, 9) end) =~ "declares 9 uncompressed bytes but holds 8"
    end
  end

  ## ---------------------------------------------------------------------
  ## End to end with -1 prefixes (which pyarrow does not produce)
  ## ---------------------------------------------------------------------

  describe "record batch with stored (-1) buffers" do
    # Takes a batch from an uncompressed golden, re-wraps its buffers the
    # way a compressing writer would and decodes it as a
    # stream. `wrap` decides per buffer index how it is stored.
    defp rewrap(wrap) do
      {:ok, %{schema: schema, batches: [batch]}} = decode("primitives", ".stream")
      %{nodes: nodes, buffers: buffers, body: body} = Body.encode(batch)
      body = IO.iodata_to_binary(body)

      {descs, new_body} =
        buffers
        |> Enum.with_index()
        |> Enum.map(fn {desc, index} ->
          case binary_part(body, desc.offset, desc.length) do
            <<>> -> <<>>
            data -> wrap.(data, index)
          end
        end)
        |> body()

      metadata =
        Metadata.encode_message(
          {:RecordBatch,
           %{
             length: batch.length,
             nodes: nodes,
             buffers: descs,
             compression: %{codec: :LZ4_FRAME, method: :BUFFER}
           }},
          byte_size(new_body)
        )

      pad = rem(8 - rem(byte_size(metadata), 8), 8)
      {schema_frame, _} = Stream.schema_message_frame(schema)

      stream =
        IO.iodata_to_binary([
          schema_frame,
          <<0xFFFFFFFF::little-32, byte_size(metadata) + pad::little-32>>,
          metadata,
          <<0::size(pad)-unit(8)>>,
          new_body,
          Stream.eos()
        ])

      case Stream.decode(stream) do
        {:ok, %{batches: [decoded]}} -> {batch, {:ok, decoded}}
        error -> {batch, error}
      end
    end

    test "every buffer stored: decoded straight out of the original body" do
      {batch, result} = rewrap(fn data, _index -> prefixed(data, -1) end)
      assert result == {:ok, batch}
    end

    test "stored and LZ4 buffers interleaved" do
      {batch, result} =
        rewrap(fn
          data, index when rem(index, 2) == 0 -> prefixed(data, -1)
          data, _index -> prefixed(frame(raw: data), byte_size(data))
        end)

      assert result == {:ok, batch}
    end

    test "a damaged buffer surfaces as an error tuple" do
      {_batch, result} = rewrap(fn data, _index -> prefixed(data, -2) end)
      assert {:error, %Arrow.DecodeError{kind: :malformed}} = result
    end
  end

  ## ---------------------------------------------------------------------
  ## Hostile input
  ## ---------------------------------------------------------------------

  describe "hostile LZ4 input" do
    test "truncation at every byte" do
      {_, _, checksummed} = List.keyfind(lz4_frames_vectors(), "linked_checksums", 0)

      frames = [
        {frame(
           [lz4: <<0xA0, "0123456789">>, lz4: <<0x04, 10::16-little, 0x00>>, raw: "end"],
           0x40
         ), 21},
        {checksummed, 200_000}
      ]

      for {data, size} <- frames, cut <- 0..(byte_size(data) - 1) do
        malformed(fn -> lz4(binary_part(data, 0, cut), size) end)
      end
    end

    test "bit flips never escape as anything but Arrow.DecodeError" do
      data =
        frame([lz4: <<0xA0, "0123456789">>, lz4: <<0x24, "ab", 12::16-little, 0x10, "!">>], 0x40)

      assert lz4(data, 21) == "0123456789ab01234567!"

      outcomes =
        for bit <- 0..(byte_size(data) * 8 - 1) do
          <<head::bitstring-size(^bit), b::1, tail::bitstring>> = data
          survives(fn -> lz4(<<head::bitstring, bxor(b, 1)::1, tail::bitstring>>, 21) end)
        end

      assert :error in outcomes
    end

    test "a declared length far beyond the data fails fast" do
      data = frame(lz4: <<0x1F, "x", 1::16-little, 255, 10, 0x00>>)

      # Refused from the lengths alone: nothing is allocated or inflated.
      message = within_memory(@mib, fn -> malformed(fn -> lz4(data, 0x7FFFFFFFFFFFFFFF) end) end)
      assert message =~ "more than"
      # Plausible for the input size, yet still more than the data holds.
      assert malformed(fn -> lz4(data, 2000) end) =~ "holds 285"
    end

    test "a decompression bomb stops at the declared length" do
      # ~60 KiB of 255-bytes per block, 4 MiB blocks: 16 blocks of 15 MB.
      extension = :binary.copy(<<255>>, 60_000)
      block = <<0x1F, "x", 1::16-little, extension::binary, 0, 0x00>>
      bomb = frame(List.duplicate({:lz4, block}, 16), 0x60, 0x70)

      # The megabyte of input and the 100,000 bytes allowed, not the
      # 240 MB the blocks describe.
      message = within_memory(8 * @mib, fn -> malformed(fn -> lz4(bomb, 100_000) end) end)
      assert message =~ "more data than its declared length"
    end
  end

  describe "hostile ZSTD input" do
    @describetag skip: if(@zstd, do: false, else: "needs OTP 28+ (:zstd)")

    setup do
      source = source("text")
      %{source: source, data: IO.iodata_to_binary(apply(:zstd, :compress, [source]))}
    end

    test "round trip, also next to stored and empty buffers", %{source: source, data: data} do
      assert inflate(:ZSTD, data, 200_000) == source

      {descs, body} = body([prefixed("stored!", -1), <<>>, prefixed(data, 200_000)])
      {new_descs, new_body} = decompress(:ZSTD, descs, body)
      assert slices(new_descs, new_body) == ["stored!", "", source]
      assert Enum.map(new_descs, & &1.offset) == [0, 8, 8]
    end

    test "output sizes around the 128 KiB streaming chunk" do
      # An empty frame, spelled out: :zstd.compress/1 of OTP 28 rejects <<>>.
      assert inflate(:ZSTD, <<0x28, 0xB5, 0x2F, 0xFD, 0x20, 0x00, 0x01, 0x00, 0x00>>, 0) == ""

      for size <- [1, 131_071, 131_072, 131_073, 262_144, 393_216, 400_000],
          source <- [
            :binary.copy(<<0>>, size),
            binary_part(:binary.copy(source("hash"), 196), 0, size)
          ] do
        data = IO.iodata_to_binary(apply(:zstd, :compress, [source]))
        assert inflate(:ZSTD, data, size) == source
      end
    end

    test "concatenated frames", %{source: source, data: data} do
      assert inflate(:ZSTD, data <> data, 400_000) == source <> source
    end

    test "truncation at every byte", %{data: data} do
      for cut <- 0..(byte_size(data) - 1) do
        malformed(fn -> inflate(:ZSTD, binary_part(data, 0, cut), 200_000) end)
      end
    end

    test "bit flips never escape as anything but Arrow.DecodeError", %{data: data} do
      outcomes =
        for bit <- 0..(byte_size(data) * 8 - 1) do
          <<head::bitstring-size(^bit), b::1, tail::bitstring>> = data

          survives(fn ->
            inflate(:ZSTD, <<head::bitstring, bxor(b, 1)::1, tail::bitstring>>, 200_000)
          end)
        end

      assert :error in outcomes
    end

    test "garbage and wrong declared lengths", %{data: data} do
      assert malformed(fn -> inflate(:ZSTD, "definitely not zstd", 19) end) =~ "ZSTD"
      assert malformed(fn -> inflate(:ZSTD, data, 199_999) end) =~ "more data"
      assert malformed(fn -> inflate(:ZSTD, data, 0x7FFFFFFFFFFFFFFF) end) =~ "holds 200000"
    end

    test "a decompression bomb stops at the declared length" do
      bomb = IO.iodata_to_binary(apply(:zstd, :compress, [:binary.copy(<<0>>, 20_000_000)]))
      assert byte_size(bomb) < 10_000

      # A megabyte is allowed (and at most one 128 KiB chunk more comes
      # out before that is noticed), not the 20 MB.
      message =
        within_memory(8 * @mib, fn -> malformed(fn -> inflate(:ZSTD, bomb, 1_000_000) end) end)

      assert message =~ "more data than its declared length"
    end
  end

  ## ---------------------------------------------------------------------
  ## Whole-file hostility: the golden with its compressed body damaged
  ## ---------------------------------------------------------------------

  describe "damaged compressed stream" do
    test "truncation anywhere yields a result tuple" do
      bin = golden("compressed.stream")

      for cut <- 0..(byte_size(bin) - 1) do
        case Stream.decode(binary_part(bin, 0, cut)) do
          {:ok, %{batches: _}} -> :ok
          {:error, _} -> :ok
        end
      end
    end

    test "corrupting the body yields Arrow.DecodeError or a decoded payload" do
      bin = golden("compressed.stream")
      {body_start, _} = :binary.match(bin, <<1::64-little, 0x184D2204::32-little>>)

      results =
        for pos <- body_start..(byte_size(bin) - 9), value <- [0x00, 0xFF, 0x80] do
          <<head::binary-size(^pos), _, tail::binary>> = bin

          case Stream.decode(<<head::binary, value, tail::binary>>) do
            {:ok, %{batches: _}} -> :ok
            {:error, %Arrow.DecodeError{}} -> :error
          end
        end

      assert :error in results
    end
  end

  ## ---------------------------------------------------------------------
  ## xxHash32
  ## ---------------------------------------------------------------------

  test "xxh32 matches the reference vectors" do
    assert Compression.xxh32("") == 0x02CC5D05
    assert Compression.xxh32("", 1) == 0x0B2CB792
    assert Compression.xxh32("a") == 0x550D7456
    assert Compression.xxh32("abc") == 0x32D153FF
    assert Compression.xxh32("Nobody inspects the spammish repetition") == 0xE2293B2F
  end
end
