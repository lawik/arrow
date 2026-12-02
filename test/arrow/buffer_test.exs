# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.BufferTest do
  use ExUnit.Case, async: true
  doctest Arrow.Buffer

  alias Arrow.Buffer

  describe "validity bitmaps" do
    test "round-trip preserves valid/null pattern" do
      for flags <- [
            [],
            [1],
            [0],
            [1, 0, 1, 1, 0],
            [1, 1, 1, 1, 1, 1, 1, 1],
            [0, 0, 0, 0, 0, 0, 0, 0, 1, 0],
            for(_ <- 1..17, do: 1)
          ] do
        {bitmap, null_count} = Buffer.pack_validity(flags)
        assert Buffer.unpack_validity(bitmap, length(flags)) == flags
        assert null_count == Enum.count(flags, &(&1 == 0))
      end
    end

    test "accepts boolean input" do
      {bitmap, null_count} = Buffer.pack_validity([true, false, true])
      assert null_count == 1
      assert Buffer.unpack_validity(bitmap, 3) == [1, 0, 1]
    end

    test "nil bitmap decodes as all-valid" do
      assert Buffer.unpack_validity(nil, 4) == [1, 1, 1, 1]
    end
  end

  describe "primitive packing" do
    test "round-trips every Tier-1 primitive kind" do
      cases = [
        {:int8, [-128, -1, 0, 1, 127]},
        {:int16, [-32_768, 0, 32_767]},
        {:int32, [-2_147_483_648, -1, 0, 1, 2_147_483_647]},
        {:int64, [-9_223_372_036_854_775_808, 0, 9_223_372_036_854_775_807]},
        {:uint8, [0, 255]},
        {:uint16, [0, 65_535]},
        {:uint32, [0, 4_294_967_295]},
        {:uint64, [0, 18_446_744_073_709_551_615]},
        {:float64, [-1.5, 0.0, 3.14159]}
      ]

      for {kind, values} <- cases do
        encoded = Buffer.pack_primitive(values, kind)
        assert Buffer.unpack_primitive(encoded, kind, length(values)) == values
      end
    end

    test "float32 round-trips within float32 precision" do
      values = [0.0, 1.0, -2.0, 0.5]
      encoded = Buffer.pack_primitive(values, :float32)
      decoded = Buffer.unpack_primitive(encoded, :float32, length(values))

      for {a, b} <- Enum.zip(values, decoded) do
        assert_in_delta a, b, 1.0e-6
      end
    end
  end

  describe "variable offsets" do
    test "offsets are cumulative starting at zero" do
      offsets = Buffer.pack_int32_offsets([3, 0, 2, 5])
      assert Buffer.unpack_int32_offsets(offsets, 4) == [0, 3, 3, 5, 10]
    end

    test "slice_variable reconstructs the original byte strings" do
      strings = ["abc", "", "de", "fghij"]
      lengths = Enum.map(strings, &byte_size/1)
      offsets = Buffer.pack_int32_offsets(lengths)
      values = IO.iodata_to_binary(strings)

      assert Buffer.slice_variable(offsets, values, length(strings)) == strings
    end
  end

  describe "non-finite floats" do
    test "unpack as atoms, for both widths, among finite values" do
      f64 =
        <<1.5::little-float-64, 0x7FF8000000000000::little-64, 0x7FF0000000000000::little-64,
          0xFFF0000000000000::little-64, 0x7FF0000000000001::little-64, -2.0::little-float-64>>

      assert Buffer.unpack_primitive(f64, :float64, 6) ==
               [1.5, :nan, :infinity, :neg_infinity, :nan, -2.0]

      f32 =
        <<1.5::little-float-32, 0x7FC00000::little-32, 0x7F800000::little-32,
          0xFF800000::little-32, 0xFFC12345::little-32>>

      assert Buffer.unpack_primitive(f32, :float32, 5) ==
               [1.5, :nan, :infinity, :neg_infinity, :nan]

      assert Buffer.primitive_at(f64, :float64, 3) == :neg_infinity
      assert Buffer.primitive_at(f64, :float64, 5) == -2.0
      assert Buffer.primitive_at(f32, :float32, 1) == :nan
    end

    test "pack from atoms, with the canonical quiet NaN" do
      assert Buffer.pack_primitive([:nan, :infinity, :neg_infinity, 1.0], :float64) ==
               <<0x7FF8000000000000::little-64, 0x7FF0000000000000::little-64,
                 0xFFF0000000000000::little-64, 1.0::little-float-64>>

      assert Buffer.pack_primitive([:nan, :infinity, :neg_infinity], :float32) ==
               <<0x7FC00000::little-32, 0x7F800000::little-32, 0xFF800000::little-32>>
    end

    test "round-trip" do
      values = [:nan, 0.0, :infinity, -0.5, :neg_infinity]

      for kind <- [:float32, :float64] do
        assert values |> Buffer.pack_primitive(kind) |> Buffer.unpack_primitive(kind, 5) == values
      end
    end
  end

  describe "pack_primitive/2 validation" do
    test "nil packs as zero" do
      assert Buffer.pack_primitive([1, nil], :int16) == <<1, 0, 0, 0>>
      assert Buffer.pack_primitive([nil, 1.0], :float32) == <<0::32, 1.0::little-float-32>>
    end

    test "out-of-range and wrong-typed values raise, naming the slot" do
      for {kind, values, slot} <- [
            {:int8, [0, 127, 128], 2},
            {:uint8, [-1], 0},
            {:int32, [0, 0, 0, 2_147_483_648], 3},
            {:uint64, [1, -1], 1},
            {:int64, ["1"], 0},
            {:int16, [1.0], 0},
            {:float64, [1.0, :oops], 1},
            {:float32, [1.0e39], 0},
            {:int128, [Integer.pow(2, 127)], 0},
            {:int256, [1, Integer.pow(2, 255)], 1}
          ] do
        error = assert_raise ArgumentError, fn -> Buffer.pack_primitive(values, kind) end
        assert error.message =~ "slot #{slot}: ", "#{kind}: #{error.message}"
      end
    end

    test "128- and 256-bit integers round-trip" do
      for {kind, bits} <- [int128: 128, int256: 256] do
        values = [-Integer.pow(2, bits - 1), -1, 0, Integer.pow(2, bits - 1) - 1]
        packed = Buffer.pack_primitive(values, kind)
        assert byte_size(packed) == div(bits, 8) * 4
        assert Buffer.unpack_primitive(packed, kind, 4) == values
        assert Buffer.primitive_at(packed, kind, 3) == List.last(values)
      end
    end
  end

  describe "validity in the unpacking pass" do
    test "unpack_primitive/4 at every length around the byte boundary" do
      for n <- 0..33 do
        values = Enum.to_list(1..n//1)
        flags = for i <- 0..(n - 1)//1, do: rem(i * 7, 3) != 0
        {bitmap, _} = Buffer.pack_validity(flags)
        expected = Enum.zip_with(values, flags, fn v, f -> if f, do: v end)

        assert Buffer.unpack_primitive(Buffer.pack_primitive(values, :int16), :int16, n, bitmap) ==
                 expected

        assert Buffer.reverse_with_validity(Enum.reverse(values), bitmap, n) == expected
        assert Buffer.reverse_with_validity(Enum.reverse(values), nil, n) == values
        assert Buffer.validity_from_list(expected) |> elem(1) == Enum.count(flags, &(not &1))
        assert Buffer.unpack_bools(bitmap, bitmap, n) == Enum.map(flags, &if(&1, do: true))
        assert Buffer.unpack_bools(bitmap, nil, n) == flags
      end
    end

    test "slice_variable/4 and slice_variable_large/4" do
      strings = ["abc", "", "de", "fghij"]
      lengths = Enum.map(strings, &byte_size/1)
      values = IO.iodata_to_binary(strings)

      assert Buffer.slice_variable(Buffer.pack_int32_offsets(lengths), values, 4, <<0b0101>>) ==
               ["abc", nil, "de", nil]

      large = Buffer.pack_int64_offsets(lengths)
      assert Buffer.slice_variable_large(large, values, 4) == strings
      assert Buffer.slice_variable_large(large, values, 4, <<0b1110>>) == [nil, "", "de", "fghij"]
      assert Buffer.unpack_int64_offsets(large, 4) == [0, 3, 3, 5, 10]
    end

    test "validity_from_list/1 omits the bitmap when nothing is nil" do
      assert Buffer.validity_from_list([]) == {nil, 0}
      assert Buffer.validity_from_list([false, 0, ""]) == {nil, 0}

      assert Buffer.validity_from_list([nil, 1, nil, 1, 1, 1, 1, 1, nil]) ==
               {<<0b11111010, 0>>, 3}
    end
  end

  describe "bitmaps" do
    test "pack_validity at every length up to three bytes" do
      for n <- 0..24 do
        flags = for i <- 0..(n - 1)//1, do: rem(i * 5, 4) != 1
        {bitmap, nulls} = Buffer.pack_validity(flags)
        assert byte_size(bitmap) == div(n + 7, 8)
        assert nulls == Enum.count(flags, &(not &1))
        assert Buffer.unpack_validity(bitmap, n) == Enum.map(flags, &if(&1, do: 1, else: 0))
        assert Buffer.count_set_bits(bitmap, n) == n - nulls
        assert Buffer.pack_bool_values(flags) == bitmap
        assert Buffer.pack_bools(flags) == bitmap

        for {flag, i} <- Enum.with_index(flags) do
          assert Buffer.valid?(bitmap, i) == flag
        end
      end
    end

    test "slice_bitmap at every offset and length" do
      flags = for i <- 0..40, do: rem(i * i + i, 7) < 3
      {bitmap, _} = Buffer.pack_validity(flags)

      for offset <- 0..41, count <- 0..(41 - offset) do
        slice = Buffer.slice_bitmap(bitmap, offset, count)
        expected = flags |> Enum.slice(offset, count) |> Enum.map(&if(&1, do: 1, else: 0))

        assert byte_size(slice) == div(count + 7, 8)
        assert Buffer.unpack_validity(slice, count) == expected
        assert Buffer.count_set_bits(slice, count) == Enum.sum(expected)
      end
    end

    test "a short bitmap raises ArgumentError" do
      assert_raise ArgumentError, fn -> Buffer.unpack_validity(<<0>>, 9) end
      assert_raise ArgumentError, fn -> Buffer.count_set_bits(<<0>>, 9) end
      assert_raise ArgumentError, fn -> Buffer.slice_bitmap(<<0>>, 3, 9) end
    end

    test "pack_bools/1 rejects anything but true, false and nil" do
      assert Buffer.pack_bools([true, nil, false, true]) == <<0b1001>>

      assert_raise ArgumentError, ~r/slot 1: 1 is not a boolean/, fn ->
        Buffer.pack_bools([true, 1])
      end
    end
  end

  describe "alignment" do
    test "padding rounds up to multiples of 8" do
      assert Buffer.padding_size(0) == 0
      assert Buffer.padding_size(1) == 7
      assert Buffer.padding_size(7) == 1
      assert Buffer.padding_size(8) == 0
      assert Buffer.padding_size(9) == 7
    end

    test "pad_to_alignment appends zero bytes" do
      assert Buffer.pad_to_alignment(<<1, 2, 3>>) == <<1, 2, 3, 0, 0, 0, 0, 0>>
      assert Buffer.pad_to_alignment(<<0::64>>) == <<0::64>>
    end
  end
end
