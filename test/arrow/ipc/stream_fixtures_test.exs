# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.Ipc.StreamFixturesTest do
  @moduledoc """
  Cross-language conformance via the `arrow-testing` `.stream` fixtures.

  Each test pairs a `.stream` file (FlatBuffers + binary body produced by
  another Arrow implementation) with its matching `.json.gz` fixture
  (the canonical Arrow integration JSON). We decode both through our
  pipeline and assert they agree:

  - schema by exact structural equality
  - batches by null-aware logical equality (`Arrow.Logical.batches_equal?/2`),
    which compares per-slot logical values while ignoring byte
    differences at null positions or in validity-bitmap padding.

  Decode failures are soft skips only for
  `{:error, %Arrow.DecodeError{kind: :unsupported}}` — the library
  deliberately rejecting a format feature; `:malformed` errors and
  anything else flunk. When `--include fixtures` is given but the corpus
  is absent, the placeholder test flunks rather than passing green.
  """

  use ExUnit.Case, async: true

  @moduletag :fixtures

  @fixtures_root Path.expand("../../../priv/arrow-testing", __DIR__)

  # Every gold directory but the big-endian one, which is rejected by
  # design. 0.14.1 is in the legacy (pre-0.15) framing.
  fixture_dirs =
    @fixtures_root
    |> Path.join("data/arrow-ipc-stream/integration/*")
    |> Path.wildcard()
    |> Enum.filter(&File.dir?/1)
    |> Enum.reject(&String.ends_with?(&1, "-bigendian"))

  # Fixtures with intentional upstream divergence between `.stream` and
  # `.json.gz` that we *don't* normalize away. Not bugs on our side; the
  # source files genuinely differ in producer-visible state.
  #
  # - generated_map_non_canonical: the IPC producer canonicalizes the Map
  #   entries child name to "entries" while the JSON fixture deliberately
  #   keeps a non-standard name.
  upstream_divergent = [
    "generated_map_non_canonical.stream"
  ]

  stream_paths =
    fixture_dirs
    |> Enum.flat_map(&Path.wildcard(Path.join(&1, "*.stream")))
    |> Enum.reject(fn p ->
      Enum.any?(upstream_divergent, &String.ends_with?(p, &1))
    end)

  if stream_paths == [] do
    test "arrow-testing corpus is present" do
      flunk("""
      `--include fixtures` was given, but no fixtures were found under
      #{@fixtures_root}.
      Run `scripts/fetch_fixtures.sh` to populate it.
      """)
    end
  else
    for path <- stream_paths do
      name = Path.relative_to(path, @fixtures_root)
      json_path = String.replace_suffix(path, ".stream", ".json.gz")

      test "stream ↔ json logically equal: #{name}" do
        stream_bin = File.read!(unquote(path))
        json_bin = unquote(json_path) |> File.read!() |> :zlib.gunzip()

        with {:ok, from_stream} <- safe_decode(:stream, stream_bin),
             {:ok, from_json} <- safe_decode(:json, json_bin) do
          assert Arrow.Logical.payloads_equivalent?(from_stream, from_json),
                 "payloads diverged between .stream and .json.gz for #{unquote(name)}"

          # The incremental decoder, fed the same bytes in small chunks,
          # sees exactly the same stream.
          assert incremental(stream_bin) == from_stream
        else
          {:skip, msg} ->
            IO.puts(:stderr, "  ⚠ skipped #{unquote(name)}: #{msg}")
        end
      end
    end

    # Foreign data must pass the strictest validation level.
    defp safe_decode(:stream, bin),
      do: classify(:stream, Arrow.Ipc.Stream.decode(bin, validate: :full))

    defp safe_decode(:json, bin), do: classify(:json, Arrow.Json.decode(bin))

    defp incremental(bin) do
      chunks = for <<chunk::binary-size(4096) <- bin>>, do: chunk
      tail = binary_part(bin, length(chunks) * 4096, rem(byte_size(bin), 4096))

      {decoder, events} =
        Enum.reduce(chunks ++ [tail], {Arrow.Ipc.Stream.decoder(validate: :full), []}, fn chunk,
                                                                                          {decoder,
                                                                                           events} ->
          {:ok, new, decoder} = Arrow.Ipc.Stream.feed(decoder, chunk)
          {decoder, events ++ new}
        end)

      assert :ok = Arrow.Ipc.Stream.finish(decoder)

      %{
        schema: decoder.schema,
        dictionaries: decoder.dictionaries,
        batches: for({:record_batch, batch, _} <- events, do: batch)
      }
    end

    defp classify(source, result) do
      case result do
        {:ok, payload} ->
          {:ok, payload}

        {:error, %Arrow.DecodeError{kind: :unsupported, message: msg}} ->
          {:skip, "#{source}: #{msg}"}

        # :malformed DecodeErrors and anything else are genuine failures.
        {:error, other} ->
          flunk("#{source} decode failed: #{inspect(other)}")
      end
    end
  end
end
