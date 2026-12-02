# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.Json do
  @moduledoc """
  Arrow integration test JSON format.

  Arrow defines a [JSON
  form](https://arrow.apache.org/docs/format/Integration.html#json-test-data-format)
  used by `apache/arrow:dev/archery` to drive cross-language conformance tests.
  Every primitive type has an unambiguous JSON representation, validity is
  encoded as `0`/`1` arrays, and offsets are explicit.

  The reader is in `Arrow.Json.Reader`; the writer in `Arrow.Json.Writer`. This
  module exposes thin shortcuts that go through Elixir's built-in `JSON`
  module, so no JSON library is needed.

  ## Non-finite floats

  The format writes floating point data as JSON numbers, and JSON has no
  number for NaN or the infinities: the integration format cannot
  represent them (the Arrow integration data generators never produce
  them). `encode/3` therefore raises `ArgumentError`, naming the column
  and slot, for a float column with a non-null `:nan`, `:infinity` or
  `:neg_infinity` slot, and `decode/1` reports a document with anything
  but a number in a float column as `:malformed`. Use the IPC formats for
  such data.

  ## Errors

  `decode/1` returns `{:ok, payload}` or `{:error, %Arrow.DecodeError{}}`
  with kind `:unsupported` (the input uses a feature this library
  deliberately rejects) or `:malformed` (the input is corrupt, truncated,
  or internally inconsistent — including invalid gzip or JSON).
  `decode!/1` raises the same error.
  """

  alias Arrow.Json.{Reader, Writer}

  @typedoc "Everything a decoded document carries: schema, dictionary registry, batches."
  @type payload :: %{
          schema: Arrow.schema(),
          dictionaries: %{optional(non_neg_integer()) => Arrow.Array.t()},
          batches: [Arrow.record_batch()]
        }

  @doc """
  Reads a JSON document (or in-memory map) into a schema, dictionaries
  registry, and list of record batches.

  Gzipped input (the arrow-testing fixtures ship as `.json.gz`) is
  detected via the gzip magic bytes and decompressed transparently;
  the magic can never start a valid JSON document.
  """
  @spec decode(binary() | map()) :: {:ok, payload()} | {:error, Arrow.DecodeError.t()}
  def decode(<<0x1F, 0x8B, _::binary>> = gzipped) do
    decode(:zlib.gunzip(gzipped))
  rescue
    e in ErlangError ->
      {:error,
       %Arrow.DecodeError{kind: :malformed, message: "invalid gzip: " <> Exception.message(e)}}
  end

  def decode(json) when is_binary(json) do
    case JSON.decode(json) do
      {:ok, %{} = decoded} -> decode(decoded)
      {:ok, _not_an_object} -> {:error, not_an_object()}
      {:error, reason} -> {:error, invalid_json(reason)}
    end
  end

  def decode(%{} = map), do: Reader.read(map)

  defp not_an_object(),
    do: %Arrow.DecodeError{kind: :malformed, message: "JSON document is not an object"}

  defp invalid_json(reason) do
    detail =
      case reason do
        {:unexpected_end, position} ->
          "unexpected end of input at position #{position}"

        {:invalid_byte, position, byte} ->
          "unexpected byte #{inspect(<<byte>>)} at position #{position}"

        # OTP's typespec says {tag, binary, position}, but the decoder
        # also produces {tag, position, binary}; inspecting both sides
        # copes with either.
        {:unexpected_sequence, a, b} ->
          {sequence, position} = if is_binary(a), do: {a, b}, else: {b, a}
          "unexpected sequence #{inspect(sequence)} at position #{inspect(position)}"

        other ->
          inspect(other)
      end

    %Arrow.DecodeError{kind: :malformed, message: "invalid JSON: " <> detail}
  end

  @doc """
  Like `decode/1`, but returns the payload directly and raises
  `Arrow.DecodeError` on failure.
  """
  @spec decode!(binary() | map()) :: payload()
  def decode!(input) do
    case decode(input) do
      {:ok, payload} -> payload
      {:error, %Arrow.DecodeError{} = e} -> raise e
    end
  end

  @doc """
  Encodes a schema plus record batches (and optional dictionaries
  registry) into the Arrow integration JSON form, as iodata.

  Dictionaries are written in ascending id order and metadata in key
  order, so the output is deterministic. Raises `ArgumentError` for data
  the format cannot represent (see "Non-finite floats" above).
  """
  @spec encode(
          Arrow.schema(),
          [Arrow.record_batch()],
          %{optional(non_neg_integer()) => Arrow.Array.t()}
        ) :: iodata()
  def encode(%{fields: _, metadata: _} = schema, batches, dictionaries \\ %{})
      when is_list(batches) and is_map(dictionaries) do
    schema
    |> Writer.write(batches, dictionaries)
    |> JSON.encode_to_iodata!()
  end
end
