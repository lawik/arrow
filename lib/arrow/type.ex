# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.Type do
  @moduledoc """
  Arrow logical types, as plain maps.

  A type is a map with a `:name` atom that says which logical type it is,
  plus one key per parameter of that type. There are no structs and no
  per-type modules: match on `%{name: ...}`.

  | `:name`              | further keys                                          | constructor                               |
  | -------------------- | ----------------------------------------------------- | ----------------------------------------- |
  | `:null`              | —                                                     | `null/0`                                  |
  | `:bool`              | —                                                     | `bool/0`                                  |
  | `:int`               | `bit_width: 8 \\| 16 \\| 32 \\| 64`, `signed: boolean` | `int/2`, `int8/0` … `int64/0`, `uint8/0` … `uint64/0` |
  | `:floating_point`    | `precision: :single \\| :double`                      | `floating_point/1`, `float32/0`, `float64/0` |
  | `:utf8`              | —                                                     | `utf8/0`                                  |
  | `:binary`            | —                                                     | `binary/0`                                |
  | `:large_utf8`        | —                                                     | `large_utf8/0`                            |
  | `:large_binary`      | —                                                     | `large_binary/0`                          |
  | `:fixed_size_binary` | `byte_width: pos_integer`                             | `fixed_size_binary/1`                     |
  | `:date`              | `unit: :day \\| :millisecond`                         | `date/1`, `date32/0`, `date64/0`          |
  | `:time`              | `bit_width: 32 \\| 64`, `unit: time_unit`             | `time/2`, `time32/1`, `time64/1`          |
  | `:timestamp`         | `unit: time_unit`, `timezone: String.t \\| nil`       | `timestamp/2`                             |
  | `:duration`          | `unit: time_unit`                                     | `duration/1`                              |
  | `:interval`          | `unit: :year_month \\| :day_time \\| :month_day_nano` | `interval/1`                              |
  | `:decimal`           | `bit_width: 32 \\| 64 \\| 128 \\| 256`, `precision: pos_integer`, `scale: integer` | `decimal/3` |
  | `:list`              | —                                                     | `list/0`                                  |
  | `:large_list`        | —                                                     | `large_list/0`                            |
  | `:fixed_size_list`   | `list_size: pos_integer`                              | `fixed_size_list/1`                       |
  | `:struct`            | —                                                     | `struct/0`                                |
  | `:map`               | `keys_sorted: boolean`                                | `map/1`                                   |

  `time_unit` is `:second | :millisecond | :microsecond | :nanosecond`.

  Every key in the table is always present — `Arrow.Type.timestamp(:second)`
  is `%{name: :timestamp, unit: :second, timezone: nil}` — so two equal
  types are `==` and a type map never carries a key that is not listed here.

  The child types of nested types (`:list`, `:large_list`,
  `:fixed_size_list`, `:struct`, `:map`) are not part of the type map. They
  live on the enclosing field's `children` (see `t:Arrow.field/0`), mirroring
  the Arrow schema layout. Dictionary encoding is likewise a property of the
  field, not a type.

  The constructors validate their parameters and raise `ArgumentError` on
  anything the table does not allow. Writing the map literal by hand is
  equally valid and is the only form usable in a pattern.

      iex> Arrow.Type.int32()
      %{name: :int, bit_width: 32, signed: true}
      iex> Arrow.Type.timestamp(:microsecond, "UTC")
      %{name: :timestamp, unit: :microsecond, timezone: "UTC"}
      iex> Arrow.Type.decimal(128, 38, 2)
      %{name: :decimal, bit_width: 128, precision: 38, scale: 2}
  """

  @time_units [:second, :millisecond, :microsecond, :nanosecond]

  @type time_unit :: :second | :millisecond | :microsecond | :nanosecond

  @type null_type :: %{name: :null}
  @type bool_type :: %{name: :bool}
  @type int_type :: %{name: :int, bit_width: 8 | 16 | 32 | 64, signed: boolean()}
  @type floating_point_type :: %{name: :floating_point, precision: :single | :double}
  @type utf8_type :: %{name: :utf8}
  @type binary_type :: %{name: :binary}
  @type large_utf8_type :: %{name: :large_utf8}
  @type large_binary_type :: %{name: :large_binary}
  @type fixed_size_binary_type :: %{name: :fixed_size_binary, byte_width: pos_integer()}
  @type date_type :: %{name: :date, unit: :day | :millisecond}
  @type time_type :: %{name: :time, bit_width: 32 | 64, unit: time_unit()}
  @type timestamp_type :: %{name: :timestamp, unit: time_unit(), timezone: String.t() | nil}
  @type duration_type :: %{name: :duration, unit: time_unit()}
  @type interval_type :: %{name: :interval, unit: :year_month | :day_time | :month_day_nano}
  @type decimal_type :: %{
          name: :decimal,
          bit_width: 32 | 64 | 128 | 256,
          precision: pos_integer(),
          scale: integer()
        }
  @type list_type :: %{name: :list}
  @type large_list_type :: %{name: :large_list}
  @type fixed_size_list_type :: %{name: :fixed_size_list, list_size: pos_integer()}
  @type struct_type :: %{name: :struct}
  @type map_type :: %{name: :map, keys_sorted: boolean()}

  @type t ::
          null_type()
          | bool_type()
          | int_type()
          | floating_point_type()
          | utf8_type()
          | binary_type()
          | large_utf8_type()
          | large_binary_type()
          | fixed_size_binary_type()
          | date_type()
          | time_type()
          | timestamp_type()
          | duration_type()
          | interval_type()
          | decimal_type()
          | list_type()
          | large_list_type()
          | fixed_size_list_type()
          | struct_type()
          | map_type()

  @typedoc """
  The physical layout of the arrays of a type — which keys an array map of
  that type carries. See `Arrow.Array` for the map shape of each layout.
  """
  @type layout ::
          :null
          | :bool
          | :fixed_width
          | :variable_binary
          | :list
          | :fixed_size_list
          | :struct

  ## ---------------------------------------------------------------------
  ## Constructors
  ## ---------------------------------------------------------------------

  @doc "The null type: every slot is null, an array carries only a length."
  @spec null() :: null_type()
  def null(), do: %{name: :null}

  @doc "The boolean type. Values are stored as a packed bitmap."
  @spec bool() :: bool_type()
  def bool(), do: %{name: :bool}

  @doc """
  An integer type of `bit_width` 8, 16, 32 or 64 bits, signed unless
  `signed` is `false`.
  """
  @spec int(8 | 16 | 32 | 64, boolean()) :: int_type()
  def int(bit_width, signed \\ true)

  def int(bit_width, signed) when bit_width in [8, 16, 32, 64] and is_boolean(signed),
    do: %{name: :int, bit_width: bit_width, signed: signed}

  def int(bit_width, signed), do: invalid!(:int, bit_width: bit_width, signed: signed)

  @doc "The signed 8-bit integer type."
  @spec int8() :: int_type()
  def int8(), do: %{name: :int, bit_width: 8, signed: true}

  @doc "The signed 16-bit integer type."
  @spec int16() :: int_type()
  def int16(), do: %{name: :int, bit_width: 16, signed: true}

  @doc "The signed 32-bit integer type."
  @spec int32() :: int_type()
  def int32(), do: %{name: :int, bit_width: 32, signed: true}

  @doc "The signed 64-bit integer type."
  @spec int64() :: int_type()
  def int64(), do: %{name: :int, bit_width: 64, signed: true}

  @doc "The unsigned 8-bit integer type."
  @spec uint8() :: int_type()
  def uint8(), do: %{name: :int, bit_width: 8, signed: false}

  @doc "The unsigned 16-bit integer type."
  @spec uint16() :: int_type()
  def uint16(), do: %{name: :int, bit_width: 16, signed: false}

  @doc "The unsigned 32-bit integer type."
  @spec uint32() :: int_type()
  def uint32(), do: %{name: :int, bit_width: 32, signed: false}

  @doc "The unsigned 64-bit integer type."
  @spec uint64() :: int_type()
  def uint64(), do: %{name: :int, bit_width: 64, signed: false}

  @doc "An IEEE-754 floating point type of `:single` or `:double` precision."
  @spec floating_point(:single | :double) :: floating_point_type()
  def floating_point(precision) when precision in [:single, :double],
    do: %{name: :floating_point, precision: precision}

  def floating_point(precision), do: invalid!(:floating_point, precision: precision)

  @doc "The 32-bit (`:single` precision) floating point type."
  @spec float32() :: floating_point_type()
  def float32(), do: %{name: :floating_point, precision: :single}

  @doc "The 64-bit (`:double` precision) floating point type."
  @spec float64() :: floating_point_type()
  def float64(), do: %{name: :floating_point, precision: :double}

  @doc "Variable-length UTF-8 strings with 32-bit offsets."
  @spec utf8() :: utf8_type()
  def utf8(), do: %{name: :utf8}

  @doc "Variable-length opaque bytes with 32-bit offsets."
  @spec binary() :: binary_type()
  def binary(), do: %{name: :binary}

  @doc "Variable-length UTF-8 strings with 64-bit offsets."
  @spec large_utf8() :: large_utf8_type()
  def large_utf8(), do: %{name: :large_utf8}

  @doc "Variable-length opaque bytes with 64-bit offsets."
  @spec large_binary() :: large_binary_type()
  def large_binary(), do: %{name: :large_binary}

  @doc "Fixed-width opaque bytes: every slot is `byte_width` bytes."
  @spec fixed_size_binary(pos_integer()) :: fixed_size_binary_type()
  def fixed_size_binary(byte_width) when is_integer(byte_width) and byte_width > 0,
    do: %{name: :fixed_size_binary, byte_width: byte_width}

  def fixed_size_binary(byte_width), do: invalid!(:fixed_size_binary, byte_width: byte_width)

  @doc """
  A date type.

  - `:day` — 32-bit days since the UNIX epoch (`Date32`).
  - `:millisecond` — 64-bit milliseconds since the UNIX epoch (`Date64`).
  """
  @spec date(:day | :millisecond) :: date_type()
  def date(unit) when unit in [:day, :millisecond], do: %{name: :date, unit: unit}
  def date(unit), do: invalid!(:date, unit: unit)

  @doc "The `Date32` type: 32-bit days since the UNIX epoch."
  @spec date32() :: date_type()
  def date32(), do: %{name: :date, unit: :day}

  @doc "The `Date64` type: 64-bit milliseconds since the UNIX epoch."
  @spec date64() :: date_type()
  def date64(), do: %{name: :date, unit: :millisecond}

  @doc """
  A time-of-day type. The bit width and the unit go together:

  - `bit_width: 32` with `:second` or `:millisecond` (`Time32`).
  - `bit_width: 64` with `:microsecond` or `:nanosecond` (`Time64`).
  """
  @spec time(32 | 64, time_unit()) :: time_type()
  def time(32, unit) when unit in [:second, :millisecond],
    do: %{name: :time, bit_width: 32, unit: unit}

  def time(64, unit) when unit in [:microsecond, :nanosecond],
    do: %{name: :time, bit_width: 64, unit: unit}

  def time(bit_width, unit), do: invalid!(:time, bit_width: bit_width, unit: unit)

  @doc "A `Time32` type in `:second` or `:millisecond`."
  @spec time32(:second | :millisecond) :: time_type()
  def time32(unit), do: time(32, unit)

  @doc "A `Time64` type in `:microsecond` or `:nanosecond`."
  @spec time64(:microsecond | :nanosecond) :: time_type()
  def time64(unit), do: time(64, unit)

  @doc """
  A 64-bit timestamp type at a fixed time unit. `timezone: nil` (the
  default) means a naive timestamp, per Arrow's distinction between naive
  and zoned timestamps.
  """
  @spec timestamp(time_unit(), String.t() | nil) :: timestamp_type()
  def timestamp(unit, timezone \\ nil)

  def timestamp(unit, timezone)
      when unit in @time_units and (is_nil(timezone) or is_binary(timezone)),
      do: %{name: :timestamp, unit: unit, timezone: timezone}

  def timestamp(unit, timezone), do: invalid!(:timestamp, unit: unit, timezone: timezone)

  @doc "A 64-bit elapsed-time type in a fixed unit."
  @spec duration(time_unit()) :: duration_type()
  def duration(unit) when unit in @time_units, do: %{name: :duration, unit: unit}
  def duration(unit), do: invalid!(:duration, unit: unit)

  @doc """
  An interval type. The unit selects the physical layout of a slot:

  - `:year_month` — int32 months, 4 bytes.
  - `:day_time` — {int32 days, int32 milliseconds}, 8 bytes.
  - `:month_day_nano` — {int32 months, int32 days, int64 nanoseconds},
    16 bytes.
  """
  @spec interval(:year_month | :day_time | :month_day_nano) :: interval_type()
  def interval(unit) when unit in [:year_month, :day_time, :month_day_nano],
    do: %{name: :interval, unit: unit}

  def interval(unit), do: invalid!(:interval, unit: unit)

  @doc """
  A fixed-point decimal type. Values are little-endian two's-complement
  integers of `bit_width` (32, 64, 128 or 256) bits, scaled by `10^-scale`.
  """
  @spec decimal(32 | 64 | 128 | 256, pos_integer(), integer()) :: decimal_type()
  def decimal(bit_width, precision, scale)
      when bit_width in [32, 64, 128, 256] and is_integer(precision) and precision > 0 and
             is_integer(scale),
      do: %{name: :decimal, bit_width: bit_width, precision: precision, scale: scale}

  def decimal(bit_width, precision, scale),
    do: invalid!(:decimal, bit_width: bit_width, precision: precision, scale: scale)

  @doc """
  Variable-length list with 32-bit offsets. The item type is the single
  child of the enclosing field.
  """
  @spec list() :: list_type()
  def list(), do: %{name: :list}

  @doc "Variable-length list with 64-bit offsets. Otherwise identical to `list/0`."
  @spec large_list() :: large_list_type()
  def large_list(), do: %{name: :large_list}

  @doc """
  Fixed-size list: every slot is exactly `list_size` items and there is no
  offsets buffer. The item type is the single child of the enclosing field.
  """
  @spec fixed_size_list(pos_integer()) :: fixed_size_list_type()
  def fixed_size_list(list_size) when is_integer(list_size) and list_size > 0,
    do: %{name: :fixed_size_list, list_size: list_size}

  def fixed_size_list(list_size), do: invalid!(:fixed_size_list, list_size: list_size)

  @doc """
  Tuple-of-columns. The members are the children of the enclosing field,
  in declaration order.
  """
  @spec struct() :: struct_type()
  def struct(), do: %{name: :struct}

  @doc """
  Map type. Structurally a `List<Struct<key, value>>`: the enclosing field
  has a single child (conventionally named "entries") of type `struct/0`,
  whose two children are the key and value fields.
  """
  @spec map(boolean()) :: map_type()
  def map(keys_sorted \\ false)
  def map(keys_sorted) when is_boolean(keys_sorted), do: %{name: :map, keys_sorted: keys_sorted}
  def map(keys_sorted), do: invalid!(:map, keys_sorted: keys_sorted)

  ## ---------------------------------------------------------------------
  ## Helpers
  ## ---------------------------------------------------------------------

  @doc """
  Returns the physical layout of arrays of `type`, which decides the keys
  of the array map (see `Arrow.Array`). Dispatches on `type.name` only.

      iex> Arrow.Type.layout(Arrow.Type.timestamp(:second))
      :fixed_width
      iex> Arrow.Type.layout(Arrow.Type.map())
      :list
  """
  @spec layout(t()) :: layout()
  def layout(%{name: :null}), do: :null
  def layout(%{name: :bool}), do: :bool

  def layout(%{name: name})
      when name in [
             :int,
             :floating_point,
             :fixed_size_binary,
             :date,
             :time,
             :timestamp,
             :duration,
             :interval,
             :decimal
           ],
      do: :fixed_width

  def layout(%{name: name}) when name in [:utf8, :binary, :large_utf8, :large_binary],
    do: :variable_binary

  def layout(%{name: name}) when name in [:list, :large_list, :map], do: :list
  def layout(%{name: :fixed_size_list}), do: :fixed_size_list
  def layout(%{name: :struct}), do: :struct

  @doc """
  Returns the `t:Arrow.Buffer.primitive_kind/0` atom of the type's values
  buffer, for the types whose slots are a single integer or float: `:int`,
  `:floating_point`, `:date`, `:time`, `:timestamp`, `:duration`,
  `:decimal` (a signed integer of the decimal's bit width) and `:interval`
  with unit `:year_month`.

      iex> Arrow.Type.primitive_kind(Arrow.Type.uint16())
      :uint16
      iex> Arrow.Type.primitive_kind(Arrow.Type.date32())
      :int32
  """
  @spec primitive_kind(t()) :: Arrow.Buffer.primitive_kind()
  def primitive_kind(%{name: :int, bit_width: 8, signed: true}), do: :int8
  def primitive_kind(%{name: :int, bit_width: 16, signed: true}), do: :int16
  def primitive_kind(%{name: :int, bit_width: 32, signed: true}), do: :int32
  def primitive_kind(%{name: :int, bit_width: 64, signed: true}), do: :int64
  def primitive_kind(%{name: :int, bit_width: 8, signed: false}), do: :uint8
  def primitive_kind(%{name: :int, bit_width: 16, signed: false}), do: :uint16
  def primitive_kind(%{name: :int, bit_width: 32, signed: false}), do: :uint32
  def primitive_kind(%{name: :int, bit_width: 64, signed: false}), do: :uint64
  def primitive_kind(%{name: :floating_point, precision: :single}), do: :float32
  def primitive_kind(%{name: :floating_point, precision: :double}), do: :float64
  def primitive_kind(%{name: :date, unit: :day}), do: :int32
  def primitive_kind(%{name: :date, unit: :millisecond}), do: :int64
  def primitive_kind(%{name: :time, bit_width: 32}), do: :int32
  def primitive_kind(%{name: :time, bit_width: 64}), do: :int64
  def primitive_kind(%{name: :timestamp}), do: :int64
  def primitive_kind(%{name: :duration}), do: :int64
  def primitive_kind(%{name: :interval, unit: :year_month}), do: :int32
  def primitive_kind(%{name: :decimal, bit_width: 32}), do: :int32
  def primitive_kind(%{name: :decimal, bit_width: 64}), do: :int64
  def primitive_kind(%{name: :decimal, bit_width: 128}), do: :int128
  def primitive_kind(%{name: :decimal, bit_width: 256}), do: :int256

  @doc """
  The number of bytes one slot occupies in the values buffer of a
  `:fixed_width` type (see `layout/1`).

      iex> Arrow.Type.byte_width(Arrow.Type.timestamp(:second))
      8
      iex> Arrow.Type.byte_width(Arrow.Type.interval(:month_day_nano))
      16
      iex> Arrow.Type.byte_width(Arrow.Type.fixed_size_binary(3))
      3
  """
  @spec byte_width(t()) :: pos_integer()
  def byte_width(%{name: :fixed_size_binary, byte_width: width}), do: width
  def byte_width(%{name: :interval, unit: :year_month}), do: 4
  def byte_width(%{name: :interval, unit: :day_time}), do: 8
  def byte_width(%{name: :interval, unit: :month_day_nano}), do: 16
  def byte_width(%{name: :floating_point, precision: :single}), do: 4
  def byte_width(%{name: :floating_point, precision: :double}), do: 8
  def byte_width(%{name: :date, unit: :day}), do: 4
  def byte_width(%{name: :date, unit: :millisecond}), do: 8
  def byte_width(%{name: name}) when name in [:timestamp, :duration], do: 8

  def byte_width(%{name: name, bit_width: bit_width}) when name in [:int, :time, :decimal],
    do: div(bit_width, 8)

  @spec invalid!(atom(), keyword()) :: no_return()
  defp invalid!(name, params) do
    raise ArgumentError,
          "invalid parameters for Arrow.Type.#{name}: " <>
            Enum.map_join(params, ", ", fn {k, v} -> "#{k}: #{inspect(v)}" end)
  end
end
