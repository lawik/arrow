defmodule Arrow.Ipc.Flatbuf do
  @moduledoc false

  @compile {:inline,
            wire_read_bool: 2,
            wire_follow_uoffset: 2,
            wire_vt_slot: 4,
            wire_read_u8: 2,
            wire_read_i8: 2,
            wire_read_u16: 2,
            wire_read_i16: 2,
            wire_read_u32: 2,
            wire_read_i32: 2,
            wire_read_i64: 2,
            wire_charge_table: 2,
            wire_charge: 2,
            wire_pad_to: 2,
            wire_put: 2,
            wire_field: 4}

  # Selectors for the per-table clauses of the merged `table__*` functions.
  @tag_binary 1
  @tag_binary_view 2
  @tag_body_compression 3
  @tag_bool 4
  @tag_date 5
  @tag_decimal 6
  @tag_dictionary_batch 7
  @tag_dictionary_encoding 8
  @tag_duration 9
  @tag_field 10
  @tag_fixed_size_binary 11
  @tag_fixed_size_list 12
  @tag_floating_point 13
  @tag_footer 14
  @tag_int 15
  @tag_interval 16
  @tag_key_value 17
  @tag_large_binary 18
  @tag_large_list 19
  @tag_large_list_view 20
  @tag_large_utf8 21
  @tag_list 22
  @tag_list_view 23
  @tag_map 24
  @tag_message 25
  @tag_null 26
  @tag_record_batch 27
  @tag_run_end_encoded 28
  @tag_schema 29
  @tag_struct_ 30
  @tag_time 31
  @tag_timestamp 32
  @tag_union 33
  @tag_utf8 34
  @tag_utf8_view 35

  @type body_compression_method_t :: :BUFFER

  @doc "Return the integer value of a variant."
  @spec body_compression_method_value(body_compression_method_t()) :: integer()
  def body_compression_method_value(:BUFFER), do: 0

  @doc "Return the variant for an integer value, or `nil`."
  @spec body_compression_method_from_value(integer()) :: body_compression_method_t() | nil
  def body_compression_method_from_value(0), do: :BUFFER
  def body_compression_method_from_value(_), do: nil

  @doc "List all variants in declared order."
  @spec body_compression_method_values() :: [body_compression_method_t()]
  def body_compression_method_values, do: [:BUFFER]

  @type compression_type_t :: :LZ4_FRAME | :ZSTD

  @doc "Return the integer value of a variant."
  @spec compression_type_value(compression_type_t()) :: integer()
  def compression_type_value(:LZ4_FRAME), do: 0
  def compression_type_value(:ZSTD), do: 1

  @doc "Return the variant for an integer value, or `nil`."
  @spec compression_type_from_value(integer()) :: compression_type_t() | nil
  def compression_type_from_value(0), do: :LZ4_FRAME
  def compression_type_from_value(1), do: :ZSTD
  def compression_type_from_value(_), do: nil

  @doc "List all variants in declared order."
  @spec compression_type_values() :: [compression_type_t()]
  def compression_type_values, do: [:LZ4_FRAME, :ZSTD]

  @type date_unit_t :: :DAY | :MILLISECOND

  @doc "Return the integer value of a variant."
  @spec date_unit_value(date_unit_t()) :: integer()
  def date_unit_value(:DAY), do: 0
  def date_unit_value(:MILLISECOND), do: 1

  @doc "Return the variant for an integer value, or `nil`."
  @spec date_unit_from_value(integer()) :: date_unit_t() | nil
  def date_unit_from_value(0), do: :DAY
  def date_unit_from_value(1), do: :MILLISECOND
  def date_unit_from_value(_), do: nil

  @doc "List all variants in declared order."
  @spec date_unit_values() :: [date_unit_t()]
  def date_unit_values, do: [:DAY, :MILLISECOND]

  @type dictionary_kind_t :: :DenseArray

  @doc "Return the integer value of a variant."
  @spec dictionary_kind_value(dictionary_kind_t()) :: integer()
  def dictionary_kind_value(:DenseArray), do: 0

  @doc "Return the variant for an integer value, or `nil`."
  @spec dictionary_kind_from_value(integer()) :: dictionary_kind_t() | nil
  def dictionary_kind_from_value(0), do: :DenseArray
  def dictionary_kind_from_value(_), do: nil

  @doc "List all variants in declared order."
  @spec dictionary_kind_values() :: [dictionary_kind_t()]
  def dictionary_kind_values, do: [:DenseArray]

  @type endianness_t :: :Little | :Big

  @doc "Return the integer value of a variant."
  @spec endianness_value(endianness_t()) :: integer()
  def endianness_value(:Little), do: 0
  def endianness_value(:Big), do: 1

  @doc "Return the variant for an integer value, or `nil`."
  @spec endianness_from_value(integer()) :: endianness_t() | nil
  def endianness_from_value(0), do: :Little
  def endianness_from_value(1), do: :Big
  def endianness_from_value(_), do: nil

  @doc "List all variants in declared order."
  @spec endianness_values() :: [endianness_t()]
  def endianness_values, do: [:Little, :Big]

  @type feature_t :: :UNUSED | :DICTIONARY_REPLACEMENT | :COMPRESSED_BODY

  @doc "Return the integer value of a variant."
  @spec feature_value(feature_t()) :: integer()
  def feature_value(:UNUSED), do: 0
  def feature_value(:DICTIONARY_REPLACEMENT), do: 1
  def feature_value(:COMPRESSED_BODY), do: 2

  @doc "Return the variant for an integer value, or `nil`."
  @spec feature_from_value(integer()) :: feature_t() | nil
  def feature_from_value(0), do: :UNUSED
  def feature_from_value(1), do: :DICTIONARY_REPLACEMENT
  def feature_from_value(2), do: :COMPRESSED_BODY
  def feature_from_value(_), do: nil

  @doc "List all variants in declared order."
  @spec feature_values() :: [feature_t()]
  def feature_values, do: [:UNUSED, :DICTIONARY_REPLACEMENT, :COMPRESSED_BODY]

  @type interval_unit_t :: :YEAR_MONTH | :DAY_TIME | :MONTH_DAY_NANO

  @doc "Return the integer value of a variant."
  @spec interval_unit_value(interval_unit_t()) :: integer()
  def interval_unit_value(:YEAR_MONTH), do: 0
  def interval_unit_value(:DAY_TIME), do: 1
  def interval_unit_value(:MONTH_DAY_NANO), do: 2

  @doc "Return the variant for an integer value, or `nil`."
  @spec interval_unit_from_value(integer()) :: interval_unit_t() | nil
  def interval_unit_from_value(0), do: :YEAR_MONTH
  def interval_unit_from_value(1), do: :DAY_TIME
  def interval_unit_from_value(2), do: :MONTH_DAY_NANO
  def interval_unit_from_value(_), do: nil

  @doc "List all variants in declared order."
  @spec interval_unit_values() :: [interval_unit_t()]
  def interval_unit_values, do: [:YEAR_MONTH, :DAY_TIME, :MONTH_DAY_NANO]

  @type metadata_version_t :: :V1 | :V2 | :V3 | :V4 | :V5

  @doc "Return the integer value of a variant."
  @spec metadata_version_value(metadata_version_t()) :: integer()
  def metadata_version_value(:V1), do: 0
  def metadata_version_value(:V2), do: 1
  def metadata_version_value(:V3), do: 2
  def metadata_version_value(:V4), do: 3
  def metadata_version_value(:V5), do: 4

  @doc "Return the variant for an integer value, or `nil`."
  @spec metadata_version_from_value(integer()) :: metadata_version_t() | nil
  def metadata_version_from_value(0), do: :V1
  def metadata_version_from_value(1), do: :V2
  def metadata_version_from_value(2), do: :V3
  def metadata_version_from_value(3), do: :V4
  def metadata_version_from_value(4), do: :V5
  def metadata_version_from_value(_), do: nil

  @doc "List all variants in declared order."
  @spec metadata_version_values() :: [metadata_version_t()]
  def metadata_version_values, do: [:V1, :V2, :V3, :V4, :V5]

  @type precision_t :: :HALF | :SINGLE | :DOUBLE

  @doc "Return the integer value of a variant."
  @spec precision_value(precision_t()) :: integer()
  def precision_value(:HALF), do: 0
  def precision_value(:SINGLE), do: 1
  def precision_value(:DOUBLE), do: 2

  @doc "Return the variant for an integer value, or `nil`."
  @spec precision_from_value(integer()) :: precision_t() | nil
  def precision_from_value(0), do: :HALF
  def precision_from_value(1), do: :SINGLE
  def precision_from_value(2), do: :DOUBLE
  def precision_from_value(_), do: nil

  @doc "List all variants in declared order."
  @spec precision_values() :: [precision_t()]
  def precision_values, do: [:HALF, :SINGLE, :DOUBLE]

  @type time_unit_t :: :SECOND | :MILLISECOND | :MICROSECOND | :NANOSECOND

  @doc "Return the integer value of a variant."
  @spec time_unit_value(time_unit_t()) :: integer()
  def time_unit_value(:SECOND), do: 0
  def time_unit_value(:MILLISECOND), do: 1
  def time_unit_value(:MICROSECOND), do: 2
  def time_unit_value(:NANOSECOND), do: 3

  @doc "Return the variant for an integer value, or `nil`."
  @spec time_unit_from_value(integer()) :: time_unit_t() | nil
  def time_unit_from_value(0), do: :SECOND
  def time_unit_from_value(1), do: :MILLISECOND
  def time_unit_from_value(2), do: :MICROSECOND
  def time_unit_from_value(3), do: :NANOSECOND
  def time_unit_from_value(_), do: nil

  @doc "List all variants in declared order."
  @spec time_unit_values() :: [time_unit_t()]
  def time_unit_values, do: [:SECOND, :MILLISECOND, :MICROSECOND, :NANOSECOND]

  @type union_mode_t :: :Sparse | :Dense

  @doc "Return the integer value of a variant."
  @spec union_mode_value(union_mode_t()) :: integer()
  def union_mode_value(:Sparse), do: 0
  def union_mode_value(:Dense), do: 1

  @doc "Return the variant for an integer value, or `nil`."
  @spec union_mode_from_value(integer()) :: union_mode_t() | nil
  def union_mode_from_value(0), do: :Sparse
  def union_mode_from_value(1), do: :Dense
  def union_mode_from_value(_), do: nil

  @doc "List all variants in declared order."
  @spec union_mode_values() :: [union_mode_t()]
  def union_mode_values, do: [:Sparse, :Dense]

  @type buffer_t :: %{offset: integer(), length: integer()}

  defp buffer__decode_vec(<<>>), do: []

  defp buffer__decode_vec(<<v0::little-signed-64, v1::little-signed-64, rest::binary>>) do
    [%{offset: v0, length: v1} | buffer__decode_vec(rest)]
  end

  @spec buffer__encode(buffer_t() | map()) :: binary()
  defp buffer__encode(value) do
    _ = value

    <<wire_check_i64(Map.get(value, :offset, 0), :offset)::little-signed-64,
      wire_check_i64(Map.get(value, :length, 0), :length)::little-signed-64>>
  end

  defp buffer__encode_vec([item | rest]), do: [buffer__encode(item) | buffer__encode_vec(rest)]
  defp buffer__encode_vec([]), do: []

  @type field_node_t :: %{length: integer(), null_count: integer()}

  defp field_node__decode_vec(<<>>), do: []

  defp field_node__decode_vec(<<v0::little-signed-64, v1::little-signed-64, rest::binary>>) do
    [%{length: v0, null_count: v1} | field_node__decode_vec(rest)]
  end

  @spec field_node__encode(field_node_t() | map()) :: binary()
  defp field_node__encode(value) do
    _ = value

    <<wire_check_i64(Map.get(value, :length, 0), :length)::little-signed-64,
      wire_check_i64(Map.get(value, :null_count, 0), :null_count)::little-signed-64>>
  end

  defp field_node__encode_vec([item | rest]),
    do: [field_node__encode(item) | field_node__encode_vec(rest)]

  defp field_node__encode_vec([]), do: []

  @type message_header_t ::
          nil
          | {:Schema, schema_t()}
          | {:DictionaryBatch, dictionary_batch_t()}
          | {:RecordBatch, record_batch_t()}

  @spec message_header__discriminator(atom()) :: non_neg_integer()
  defp message_header__discriminator(:NONE), do: 0
  defp message_header__discriminator(:Schema), do: 1
  defp message_header__discriminator(:DictionaryBatch), do: 2
  defp message_header__discriminator(:RecordBatch), do: 3

  defp message_header__decode_variant(_buf, 0, _abs_pos, _depth, budget), do: {nil, budget}

  defp message_header__decode_variant(buf, 1, abs_pos, depth, budget) do
    {value, budget} = table__decode_at(@tag_schema, buf, abs_pos, depth, budget)
    {{:Schema, value}, budget}
  end

  defp message_header__decode_variant(buf, 2, abs_pos, depth, budget) do
    {value, budget} = table__decode_at(@tag_dictionary_batch, buf, abs_pos, depth, budget)
    {{:DictionaryBatch, value}, budget}
  end

  defp message_header__decode_variant(buf, 3, abs_pos, depth, budget) do
    {value, budget} = table__decode_at(@tag_record_batch, buf, abs_pos, depth, budget)
    {{:RecordBatch, value}, budget}
  end

  defp message_header__decode_variant(_buf, 4, _abs_pos, _depth, _budget),
    do: throw({:flatbuf_limit, {:excluded_union_member, :Tensor}})

  defp message_header__decode_variant(_buf, 5, _abs_pos, _depth, _budget),
    do: throw({:flatbuf_limit, {:excluded_union_member, :SparseTensor}})

  defp message_header__decode_variant(_buf, disc, _abs_pos, _depth, budget),
    do: {{:unknown_variant, disc}, budget}

  defp message_header__build_variant(b, :NONE, _value), do: {b, nil}
  defp message_header__build_variant(b, :Schema, value), do: table__build(@tag_schema, b, value)

  defp message_header__build_variant(b, :DictionaryBatch, value),
    do: table__build(@tag_dictionary_batch, b, value)

  defp message_header__build_variant(b, :RecordBatch, value),
    do: table__build(@tag_record_batch, b, value)

  defp message_header__build_variant(_b, :Tensor, _value),
    do: throw({:excluded_union_member, :Tensor})

  defp message_header__build_variant(_b, :SparseTensor, _value),
    do: throw({:excluded_union_member, :SparseTensor})

  @type type_t ::
          nil
          | {:Null, null_t()}
          | {:Int, int_t()}
          | {:FloatingPoint, floating_point_t()}
          | {:Binary, binary_t()}
          | {:Utf8, utf8_t()}
          | {:Bool, bool_t()}
          | {:Decimal, decimal_t()}
          | {:Date, date_t()}
          | {:Time, time_t()}
          | {:Timestamp, timestamp_t()}
          | {:Interval, interval_t()}
          | {:List, list_t()}
          | {:Struct_, struct__t()}
          | {:Union, union_t()}
          | {:FixedSizeBinary, fixed_size_binary_t()}
          | {:FixedSizeList, fixed_size_list_t()}
          | {:Map, map_t()}
          | {:Duration, duration_t()}
          | {:LargeBinary, large_binary_t()}
          | {:LargeUtf8, large_utf8_t()}
          | {:LargeList, large_list_t()}
          | {:RunEndEncoded, run_end_encoded_t()}
          | {:BinaryView, binary_view_t()}
          | {:Utf8View, utf8_view_t()}
          | {:ListView, list_view_t()}
          | {:LargeListView, large_list_view_t()}

  @spec type__discriminator(atom()) :: non_neg_integer()
  defp type__discriminator(:NONE), do: 0
  defp type__discriminator(:Null), do: 1
  defp type__discriminator(:Int), do: 2
  defp type__discriminator(:FloatingPoint), do: 3
  defp type__discriminator(:Binary), do: 4
  defp type__discriminator(:Utf8), do: 5
  defp type__discriminator(:Bool), do: 6
  defp type__discriminator(:Decimal), do: 7
  defp type__discriminator(:Date), do: 8
  defp type__discriminator(:Time), do: 9
  defp type__discriminator(:Timestamp), do: 10
  defp type__discriminator(:Interval), do: 11
  defp type__discriminator(:List), do: 12
  defp type__discriminator(:Struct_), do: 13
  defp type__discriminator(:Union), do: 14
  defp type__discriminator(:FixedSizeBinary), do: 15
  defp type__discriminator(:FixedSizeList), do: 16
  defp type__discriminator(:Map), do: 17
  defp type__discriminator(:Duration), do: 18
  defp type__discriminator(:LargeBinary), do: 19
  defp type__discriminator(:LargeUtf8), do: 20
  defp type__discriminator(:LargeList), do: 21
  defp type__discriminator(:RunEndEncoded), do: 22
  defp type__discriminator(:BinaryView), do: 23
  defp type__discriminator(:Utf8View), do: 24
  defp type__discriminator(:ListView), do: 25
  defp type__discriminator(:LargeListView), do: 26

  defp type__decode_variant(_buf, 0, _abs_pos, _depth, budget), do: {nil, budget}

  defp type__decode_variant(buf, 1, abs_pos, depth, budget) do
    {value, budget} = table__decode_at(@tag_null, buf, abs_pos, depth, budget)
    {{:Null, value}, budget}
  end

  defp type__decode_variant(buf, 2, abs_pos, depth, budget) do
    {value, budget} = table__decode_at(@tag_int, buf, abs_pos, depth, budget)
    {{:Int, value}, budget}
  end

  defp type__decode_variant(buf, 3, abs_pos, depth, budget) do
    {value, budget} = table__decode_at(@tag_floating_point, buf, abs_pos, depth, budget)
    {{:FloatingPoint, value}, budget}
  end

  defp type__decode_variant(buf, 4, abs_pos, depth, budget) do
    {value, budget} = table__decode_at(@tag_binary, buf, abs_pos, depth, budget)
    {{:Binary, value}, budget}
  end

  defp type__decode_variant(buf, 5, abs_pos, depth, budget) do
    {value, budget} = table__decode_at(@tag_utf8, buf, abs_pos, depth, budget)
    {{:Utf8, value}, budget}
  end

  defp type__decode_variant(buf, 6, abs_pos, depth, budget) do
    {value, budget} = table__decode_at(@tag_bool, buf, abs_pos, depth, budget)
    {{:Bool, value}, budget}
  end

  defp type__decode_variant(buf, 7, abs_pos, depth, budget) do
    {value, budget} = table__decode_at(@tag_decimal, buf, abs_pos, depth, budget)
    {{:Decimal, value}, budget}
  end

  defp type__decode_variant(buf, 8, abs_pos, depth, budget) do
    {value, budget} = table__decode_at(@tag_date, buf, abs_pos, depth, budget)
    {{:Date, value}, budget}
  end

  defp type__decode_variant(buf, 9, abs_pos, depth, budget) do
    {value, budget} = table__decode_at(@tag_time, buf, abs_pos, depth, budget)
    {{:Time, value}, budget}
  end

  defp type__decode_variant(buf, 10, abs_pos, depth, budget) do
    {value, budget} = table__decode_at(@tag_timestamp, buf, abs_pos, depth, budget)
    {{:Timestamp, value}, budget}
  end

  defp type__decode_variant(buf, 11, abs_pos, depth, budget) do
    {value, budget} = table__decode_at(@tag_interval, buf, abs_pos, depth, budget)
    {{:Interval, value}, budget}
  end

  defp type__decode_variant(buf, 12, abs_pos, depth, budget) do
    {value, budget} = table__decode_at(@tag_list, buf, abs_pos, depth, budget)
    {{:List, value}, budget}
  end

  defp type__decode_variant(buf, 13, abs_pos, depth, budget) do
    {value, budget} = table__decode_at(@tag_struct_, buf, abs_pos, depth, budget)
    {{:Struct_, value}, budget}
  end

  defp type__decode_variant(buf, 14, abs_pos, depth, budget) do
    {value, budget} = table__decode_at(@tag_union, buf, abs_pos, depth, budget)
    {{:Union, value}, budget}
  end

  defp type__decode_variant(buf, 15, abs_pos, depth, budget) do
    {value, budget} = table__decode_at(@tag_fixed_size_binary, buf, abs_pos, depth, budget)
    {{:FixedSizeBinary, value}, budget}
  end

  defp type__decode_variant(buf, 16, abs_pos, depth, budget) do
    {value, budget} = table__decode_at(@tag_fixed_size_list, buf, abs_pos, depth, budget)
    {{:FixedSizeList, value}, budget}
  end

  defp type__decode_variant(buf, 17, abs_pos, depth, budget) do
    {value, budget} = table__decode_at(@tag_map, buf, abs_pos, depth, budget)
    {{:Map, value}, budget}
  end

  defp type__decode_variant(buf, 18, abs_pos, depth, budget) do
    {value, budget} = table__decode_at(@tag_duration, buf, abs_pos, depth, budget)
    {{:Duration, value}, budget}
  end

  defp type__decode_variant(buf, 19, abs_pos, depth, budget) do
    {value, budget} = table__decode_at(@tag_large_binary, buf, abs_pos, depth, budget)
    {{:LargeBinary, value}, budget}
  end

  defp type__decode_variant(buf, 20, abs_pos, depth, budget) do
    {value, budget} = table__decode_at(@tag_large_utf8, buf, abs_pos, depth, budget)
    {{:LargeUtf8, value}, budget}
  end

  defp type__decode_variant(buf, 21, abs_pos, depth, budget) do
    {value, budget} = table__decode_at(@tag_large_list, buf, abs_pos, depth, budget)
    {{:LargeList, value}, budget}
  end

  defp type__decode_variant(buf, 22, abs_pos, depth, budget) do
    {value, budget} = table__decode_at(@tag_run_end_encoded, buf, abs_pos, depth, budget)
    {{:RunEndEncoded, value}, budget}
  end

  defp type__decode_variant(buf, 23, abs_pos, depth, budget) do
    {value, budget} = table__decode_at(@tag_binary_view, buf, abs_pos, depth, budget)
    {{:BinaryView, value}, budget}
  end

  defp type__decode_variant(buf, 24, abs_pos, depth, budget) do
    {value, budget} = table__decode_at(@tag_utf8_view, buf, abs_pos, depth, budget)
    {{:Utf8View, value}, budget}
  end

  defp type__decode_variant(buf, 25, abs_pos, depth, budget) do
    {value, budget} = table__decode_at(@tag_list_view, buf, abs_pos, depth, budget)
    {{:ListView, value}, budget}
  end

  defp type__decode_variant(buf, 26, abs_pos, depth, budget) do
    {value, budget} = table__decode_at(@tag_large_list_view, buf, abs_pos, depth, budget)
    {{:LargeListView, value}, budget}
  end

  defp type__decode_variant(_buf, disc, _abs_pos, _depth, budget),
    do: {{:unknown_variant, disc}, budget}

  defp type__build_variant(b, :NONE, _value), do: {b, nil}
  defp type__build_variant(b, :Null, value), do: table__build(@tag_null, b, value)
  defp type__build_variant(b, :Int, value), do: table__build(@tag_int, b, value)

  defp type__build_variant(b, :FloatingPoint, value),
    do: table__build(@tag_floating_point, b, value)

  defp type__build_variant(b, :Binary, value), do: table__build(@tag_binary, b, value)
  defp type__build_variant(b, :Utf8, value), do: table__build(@tag_utf8, b, value)
  defp type__build_variant(b, :Bool, value), do: table__build(@tag_bool, b, value)
  defp type__build_variant(b, :Decimal, value), do: table__build(@tag_decimal, b, value)
  defp type__build_variant(b, :Date, value), do: table__build(@tag_date, b, value)
  defp type__build_variant(b, :Time, value), do: table__build(@tag_time, b, value)
  defp type__build_variant(b, :Timestamp, value), do: table__build(@tag_timestamp, b, value)
  defp type__build_variant(b, :Interval, value), do: table__build(@tag_interval, b, value)
  defp type__build_variant(b, :List, value), do: table__build(@tag_list, b, value)
  defp type__build_variant(b, :Struct_, value), do: table__build(@tag_struct_, b, value)
  defp type__build_variant(b, :Union, value), do: table__build(@tag_union, b, value)

  defp type__build_variant(b, :FixedSizeBinary, value),
    do: table__build(@tag_fixed_size_binary, b, value)

  defp type__build_variant(b, :FixedSizeList, value),
    do: table__build(@tag_fixed_size_list, b, value)

  defp type__build_variant(b, :Map, value), do: table__build(@tag_map, b, value)
  defp type__build_variant(b, :Duration, value), do: table__build(@tag_duration, b, value)
  defp type__build_variant(b, :LargeBinary, value), do: table__build(@tag_large_binary, b, value)
  defp type__build_variant(b, :LargeUtf8, value), do: table__build(@tag_large_utf8, b, value)
  defp type__build_variant(b, :LargeList, value), do: table__build(@tag_large_list, b, value)

  defp type__build_variant(b, :RunEndEncoded, value),
    do: table__build(@tag_run_end_encoded, b, value)

  defp type__build_variant(b, :BinaryView, value), do: table__build(@tag_binary_view, b, value)
  defp type__build_variant(b, :Utf8View, value), do: table__build(@tag_utf8_view, b, value)
  defp type__build_variant(b, :ListView, value), do: table__build(@tag_list_view, b, value)

  defp type__build_variant(b, :LargeListView, value),
    do: table__build(@tag_large_list_view, b, value)

  @type binary_t :: %{}

  @type binary_view_t :: %{}

  @type body_compression_t :: %{
          codec: compression_type_t() | nil,
          method: body_compression_method_t() | nil
        }

  @type bool_t :: %{}

  @type date_t :: %{unit: date_unit_t() | nil}

  @type decimal_t :: %{
          precision: integer() | nil,
          scale: integer() | nil,
          bitWidth: integer() | nil
        }

  @type dictionary_batch_t :: %{
          id: integer() | nil,
          data: record_batch_t() | nil,
          isDelta: boolean()
        }

  @type dictionary_encoding_t :: %{
          id: integer() | nil,
          indexType: int_t() | nil,
          isOrdered: boolean(),
          dictionaryKind: dictionary_kind_t() | nil
        }

  @type duration_t :: %{unit: time_unit_t() | nil}

  @type field_t :: %{
          name: String.t() | nil,
          nullable: boolean(),
          type: type_t(),
          dictionary: dictionary_encoding_t() | nil,
          children: [field_t() | nil],
          custom_metadata: [key_value_t() | nil]
        }

  @type fixed_size_binary_t :: %{byteWidth: integer() | nil}

  @type fixed_size_list_t :: %{listSize: integer() | nil}

  @type floating_point_t :: %{precision: precision_t() | nil}

  @type int_t :: %{bitWidth: integer() | nil, is_signed: boolean()}

  @type interval_t :: %{unit: interval_unit_t() | nil}

  @type key_value_t :: %{key: String.t() | nil, value: String.t() | nil}

  @type large_binary_t :: %{}

  @type large_list_t :: %{}

  @type large_list_view_t :: %{}

  @type large_utf8_t :: %{}

  @type list_t :: %{}

  @type list_view_t :: %{}

  @type map_t :: %{keysSorted: boolean()}

  @type message_t :: %{
          version: metadata_version_t() | nil,
          header: message_header_t(),
          bodyLength: integer() | nil,
          custom_metadata: [key_value_t() | nil]
        }

  @doc """
  Decode a buffer whose root is this table.

  Returns `{:ok, message_t()}` on success or `{:error, {:malformed_buffer, exception}}`
  if the buffer is truncated or has out-of-range offsets. Other
  exceptions (programmer bugs in the caller, etc.) propagate.

  Decoding is bounded so a small hostile buffer cannot demand
  unbounded work (FlatBuffers offsets may legally point many times
  at one shared subtree):

  ## Options

    * `:max_depth` — how many levels of nested tables to follow
      before failing with `{:error, :depth_exceeded}` (default: 64).
    * `:budget` — how much data the decode may visit before failing
      with `{:error, :budget_exceeded}`, in bytes: each table
      visited costs 4, each vector element its size in bytes.
      Defaults to the buffer's byte size (at least 1024), which a
      buffer that shares no subtrees cannot exceed. Pass an integer
      or `:infinity`.
  """
  @spec decode_message(binary(), keyword()) :: {:ok, message_t()} | {:error, term()}
  def decode_message(buf, opts \\ []) when is_binary(buf) and is_list(opts) do
    {depth, budget} = wire_decode_limits(buf, opts)

    try do
      {value, _budget} =
        table__decode_at(@tag_message, buf, wire_root_table_pos(buf), depth, budget)

      {:ok, value}
    rescue
      e in [MatchError, ArgumentError, FunctionClauseError] ->
        {:error, {:malformed_buffer, e}}
    catch
      {:flatbuf_limit, reason} -> {:error, reason}
    end
  end

  @doc """
  Decode a size-prefixed buffer whose root is this table.

  The leading 4-byte little-endian size is stripped; the remainder is
  decoded as a standard buffer. Takes the same options as `decode_message/2`.
  """
  @spec decode_size_prefixed_message(binary(), keyword()) :: {:ok, message_t()} | {:error, term()}
  def decode_size_prefixed_message(buf, opts \\ [])

  def decode_size_prefixed_message(<<size::little-32, rest::binary>>, opts)
      when byte_size(rest) >= size do
    decode_message(binary_part(rest, 0, size), opts)
  end

  def decode_size_prefixed_message(buf, _opts) when is_binary(buf) do
    {:error, :truncated_size_prefix}
  end

  @doc """
  Encode a value to a complete buffer with this table as the root.

  Never raises: a missing required field, an out-of-range or
  wrong-typed scalar, or any other malformed input map comes back
  as `{:error, reason}`. Scalar/required problems carry a precise
  tagged reason (`{:invalid_scalar, ...}`, `{:flatbuf_required, ...}`);
  other structural mistakes (a bad enum/union variant, a non-list
  where a vector is expected) come back as
  `{:error, {:invalid_input, exception}}`.
  """
  @spec encode_message(message_t() | map()) :: {:ok, binary()} | {:error, term()}
  def encode_message(value) when is_map(value) do
    try do
      builder = wire_new_builder()
      {builder, root_addr} = build_message(builder, value)
      builder = wire_finish(builder, root_addr, [])
      {:ok, wire_to_binary(builder)}
    rescue
      e in [FunctionClauseError, CaseClauseError, ArgumentError, KeyError] ->
        {:error, {:invalid_input, e}}
    catch
      {:flatbuf_required, _} = err -> {:error, err}
      {:scalar_out_of_range, _, _, _} = err -> {:error, err}
      {:invalid_scalar, _, _, _} = err -> {:error, err}
      {:excluded_union_member, _} = err -> {:error, err}
    end
  end

  @doc "Encode the value with a leading 4-byte size prefix. See `encode_message/1`."
  @spec encode_size_prefixed_message(message_t() | map()) :: {:ok, binary()} | {:error, term()}
  def encode_size_prefixed_message(value) when is_map(value) do
    try do
      builder = wire_new_builder()
      {builder, root_addr} = build_message(builder, value)
      builder = wire_finish(builder, root_addr, size_prefix: true)
      {:ok, wire_to_binary(builder)}
    rescue
      e in [FunctionClauseError, CaseClauseError, ArgumentError, KeyError] ->
        {:error, {:invalid_input, e}}
    catch
      {:flatbuf_required, _} = err -> {:error, err}
      {:scalar_out_of_range, _, _, _} = err -> {:error, err}
      {:invalid_scalar, _, _, _} = err -> {:error, err}
      {:excluded_union_member, _} = err -> {:error, err}
    end
  end

  @doc "Build this table inside an existing builder. Returns `{builder, addr}`."
  def build_message(builder, value) when is_map(value) do
    b = builder

    {b, disc_header, addr_header} =
      case Map.get(value, :header) do
        nil ->
          {b, 0, nil}

        {variant_atom, variant_value} ->
          {b2, addr} = message_header__build_variant(b, variant_atom, variant_value)
          {b2, message_header__discriminator(variant_atom), addr}
      end

    {b, addr_custom_metadata} =
      case Map.get(value, :custom_metadata) do
        nil ->
          {b, nil}

        list when is_list(list) ->
          list = list
          {b, addrs} = table__build_vec(@tag_key_value, b, list, [])
          wire_offset_vector(b, addrs)
      end

    b = wire_start_table(b)
    b = wire_add_field_offset(b, 12, addr_custom_metadata)
    b = wire_add_i64(b, 10, wire_check_i64(Map.get(value, :bodyLength, 0), :bodyLength), 0)
    b = wire_add_field_offset(b, 8, addr_header)
    b = wire_add_u8(b, 6, disc_header, 0)

    b =
      case Map.get(value, :version, :V1) do
        nil -> throw({:invalid_scalar, :version, :i16, nil})
        v -> wire_add_i16(b, 4, metadata_version_value(v), 0)
      end

    wire_end_table(b)
  end

  @type null_t :: %{}

  @type record_batch_t :: %{
          length: integer() | nil,
          nodes: [field_node_t() | nil],
          buffers: [buffer_t() | nil],
          compression: body_compression_t() | nil,
          variadicBufferCounts: [integer() | nil]
        }

  @type run_end_encoded_t :: %{}

  @type schema_t :: %{
          endianness: endianness_t() | nil,
          fields: [field_t() | nil],
          custom_metadata: [key_value_t() | nil],
          features: [feature_t() | nil]
        }

  @type struct__t :: %{}

  @type time_t :: %{unit: time_unit_t() | nil, bitWidth: integer() | nil}

  @type timestamp_t :: %{unit: time_unit_t() | nil, timezone: String.t() | nil}

  @type union_t :: %{mode: union_mode_t() | nil, typeIds: [integer() | nil]}

  @type utf8_t :: %{}

  @type utf8_view_t :: %{}

  @type block_t :: %{offset: integer(), metaDataLength: integer(), bodyLength: integer()}

  defp block__decode_vec(<<>>), do: []

  defp block__decode_vec(
         <<v0::little-signed-64, v1::little-signed-32, _::size(32), v2::little-signed-64,
           rest::binary>>
       ) do
    [%{offset: v0, metaDataLength: v1, bodyLength: v2} | block__decode_vec(rest)]
  end

  @spec block__encode(block_t() | map()) :: binary()
  defp block__encode(value) do
    _ = value

    <<wire_check_i64(Map.get(value, :offset, 0), :offset)::little-signed-64,
      wire_check_i32(Map.get(value, :metaDataLength, 0), :metaDataLength)::little-signed-32,
      0::size(32), wire_check_i64(Map.get(value, :bodyLength, 0), :bodyLength)::little-signed-64>>
  end

  defp block__encode_vec([item | rest]), do: [block__encode(item) | block__encode_vec(rest)]
  defp block__encode_vec([]), do: []

  @type footer_t :: %{
          version: metadata_version_t() | nil,
          schema: schema_t() | nil,
          dictionaries: [block_t() | nil],
          recordBatches: [block_t() | nil],
          custom_metadata: [key_value_t() | nil]
        }

  @doc """
  Decode a buffer whose root is this table.

  Returns `{:ok, footer_t()}` on success or `{:error, {:malformed_buffer, exception}}`
  if the buffer is truncated or has out-of-range offsets. Other
  exceptions (programmer bugs in the caller, etc.) propagate.

  Decoding is bounded so a small hostile buffer cannot demand
  unbounded work (FlatBuffers offsets may legally point many times
  at one shared subtree):

  ## Options

    * `:max_depth` — how many levels of nested tables to follow
      before failing with `{:error, :depth_exceeded}` (default: 64).
    * `:budget` — how much data the decode may visit before failing
      with `{:error, :budget_exceeded}`, in bytes: each table
      visited costs 4, each vector element its size in bytes.
      Defaults to the buffer's byte size (at least 1024), which a
      buffer that shares no subtrees cannot exceed. Pass an integer
      or `:infinity`.
  """
  @spec decode_footer(binary(), keyword()) :: {:ok, footer_t()} | {:error, term()}
  def decode_footer(buf, opts \\ []) when is_binary(buf) and is_list(opts) do
    {depth, budget} = wire_decode_limits(buf, opts)

    try do
      {value, _budget} =
        table__decode_at(@tag_footer, buf, wire_root_table_pos(buf), depth, budget)

      {:ok, value}
    rescue
      e in [MatchError, ArgumentError, FunctionClauseError] ->
        {:error, {:malformed_buffer, e}}
    catch
      {:flatbuf_limit, reason} -> {:error, reason}
    end
  end

  @doc """
  Decode a size-prefixed buffer whose root is this table.

  The leading 4-byte little-endian size is stripped; the remainder is
  decoded as a standard buffer. Takes the same options as `decode_footer/2`.
  """
  @spec decode_size_prefixed_footer(binary(), keyword()) :: {:ok, footer_t()} | {:error, term()}
  def decode_size_prefixed_footer(buf, opts \\ [])

  def decode_size_prefixed_footer(<<size::little-32, rest::binary>>, opts)
      when byte_size(rest) >= size do
    decode_footer(binary_part(rest, 0, size), opts)
  end

  def decode_size_prefixed_footer(buf, _opts) when is_binary(buf) do
    {:error, :truncated_size_prefix}
  end

  @doc """
  Encode a value to a complete buffer with this table as the root.

  Never raises: a missing required field, an out-of-range or
  wrong-typed scalar, or any other malformed input map comes back
  as `{:error, reason}`. Scalar/required problems carry a precise
  tagged reason (`{:invalid_scalar, ...}`, `{:flatbuf_required, ...}`);
  other structural mistakes (a bad enum/union variant, a non-list
  where a vector is expected) come back as
  `{:error, {:invalid_input, exception}}`.
  """
  @spec encode_footer(footer_t() | map()) :: {:ok, binary()} | {:error, term()}
  def encode_footer(value) when is_map(value) do
    try do
      builder = wire_new_builder()
      {builder, root_addr} = build_footer(builder, value)
      builder = wire_finish(builder, root_addr, [])
      {:ok, wire_to_binary(builder)}
    rescue
      e in [FunctionClauseError, CaseClauseError, ArgumentError, KeyError] ->
        {:error, {:invalid_input, e}}
    catch
      {:flatbuf_required, _} = err -> {:error, err}
      {:scalar_out_of_range, _, _, _} = err -> {:error, err}
      {:invalid_scalar, _, _, _} = err -> {:error, err}
      {:excluded_union_member, _} = err -> {:error, err}
    end
  end

  @doc "Encode the value with a leading 4-byte size prefix. See `encode_footer/1`."
  @spec encode_size_prefixed_footer(footer_t() | map()) :: {:ok, binary()} | {:error, term()}
  def encode_size_prefixed_footer(value) when is_map(value) do
    try do
      builder = wire_new_builder()
      {builder, root_addr} = build_footer(builder, value)
      builder = wire_finish(builder, root_addr, size_prefix: true)
      {:ok, wire_to_binary(builder)}
    rescue
      e in [FunctionClauseError, CaseClauseError, ArgumentError, KeyError] ->
        {:error, {:invalid_input, e}}
    catch
      {:flatbuf_required, _} = err -> {:error, err}
      {:scalar_out_of_range, _, _, _} = err -> {:error, err}
      {:invalid_scalar, _, _, _} = err -> {:error, err}
      {:excluded_union_member, _} = err -> {:error, err}
    end
  end

  @doc "Build this table inside an existing builder. Returns `{builder, addr}`."
  def build_footer(builder, value) when is_map(value) do
    b = builder

    {b, addr_schema} =
      case Map.get(value, :schema) do
        nil -> {b, nil}
        v -> table__build(@tag_schema, b, v)
      end

    {b, addr_dictionaries} =
      case Map.get(value, :dictionaries) do
        nil ->
          {b, nil}

        list when is_list(list) ->
          wire_create_vector(b, block__encode_vec(list), length(list), 24, 8)
      end

    {b, addr_recordBatches} =
      case Map.get(value, :recordBatches) do
        nil ->
          {b, nil}

        list when is_list(list) ->
          wire_create_vector(b, block__encode_vec(list), length(list), 24, 8)
      end

    {b, addr_custom_metadata} =
      case Map.get(value, :custom_metadata) do
        nil ->
          {b, nil}

        list when is_list(list) ->
          list = list
          {b, addrs} = table__build_vec(@tag_key_value, b, list, [])
          wire_offset_vector(b, addrs)
      end

    b = wire_start_table(b)
    b = wire_add_field_offset(b, 12, addr_custom_metadata)
    b = wire_add_field_offset(b, 10, addr_recordBatches)
    b = wire_add_field_offset(b, 8, addr_dictionaries)
    b = wire_add_field_offset(b, 6, addr_schema)

    b =
      case Map.get(value, :version, :V1) do
        nil -> throw({:invalid_scalar, :version, :i16, nil})
        v -> wire_add_i16(b, 4, metadata_version_value(v), 0)
      end

    wire_end_table(b)
  end

  @doc """
  Create an empty builder for the `build_*` functions.

  `build_<type>(builder, value)` writes one table (and everything it
  references) and returns `{builder, addr}`; pass the root table's
  `addr` to `finish/3` to get the buffer. The `encode_<type>/1`
  functions do all of that in one call.
  """
  @spec new_builder() :: map()
  def new_builder, do: wire_new_builder()

  @doc """
  Finish `builder` with the table at `root_addr` as the buffer root
  and return the buffer.

  Options: `:file_identifier` (a 4-byte binary written after the root
  offset) and `:size_prefix` (`true` prepends the u32 buffer size).
  """
  @spec finish(map(), non_neg_integer(), keyword()) :: binary()
  def finish(builder, root_addr, opts \\ []) do
    builder |> wire_finish(root_addr, opts) |> wire_to_binary()
  end

  defp wire_read_bool(buf, off), do: wire_read_u8(buf, off) != 0

  defp wire_follow_uoffset(buf, off), do: off + wire_read_u32(buf, off)

  defp wire_root_table_pos(buf), do: wire_follow_uoffset(buf, 0)

  defp wire_vt_slot(buf, vt, vt_size, slot) do
    if slot < vt_size, do: wire_read_u16(buf, vt + slot), else: 0
  end

  defp wire_read_string_at(buf, pos) do
    <<_::binary-size(^pos), len::little-32, str::binary-size(len), _::binary>> = buf
    str
  end

  defp wire_read_vector_count(buf, pos), do: wire_read_u32(buf, pos)

  defp wire_read_u8(buf, off) do
    <<_::binary-size(^off), v::8, _::binary>> = buf
    v
  end

  defp wire_put_u8(b, slot, v), do: wire_field(b, slot, 1, <<v::8>>)

  defp wire_add_u8(b, _slot, v, default) when v == default, do: b
  defp wire_add_u8(b, slot, v, _default), do: wire_put_u8(b, slot, v)

  defp wire_read_i8(buf, off) do
    <<_::binary-size(^off), v::signed-8, _::binary>> = buf
    v
  end

  defp wire_put_i8(b, slot, v), do: wire_field(b, slot, 1, <<v::signed-8>>)

  defp wire_add_i8(b, _slot, v, default) when v == default, do: b
  defp wire_add_i8(b, slot, v, _default), do: wire_put_i8(b, slot, v)

  defp wire_read_u16(buf, off) do
    <<_::binary-size(^off), v::little-16, _::binary>> = buf
    v
  end

  defp wire_read_i16(buf, off) do
    <<_::binary-size(^off), v::little-signed-16, _::binary>> = buf
    v
  end

  defp wire_put_i16(b, slot, v), do: wire_field(b, slot, 2, <<v::little-signed-16>>)

  defp wire_add_i16(b, _slot, v, default) when v == default, do: b
  defp wire_add_i16(b, slot, v, _default), do: wire_put_i16(b, slot, v)

  defp wire_read_u32(buf, off) do
    <<_::binary-size(^off), v::little-32, _::binary>> = buf
    v
  end

  defp wire_read_i32(buf, off) do
    <<_::binary-size(^off), v::little-signed-32, _::binary>> = buf
    v
  end

  defp wire_vec_i32(<<v::little-signed-32, rest::binary>>), do: [v | wire_vec_i32(rest)]
  defp wire_vec_i32(<<>>), do: []

  defp wire_check_i32(value, _field)
       when is_integer(value) and value >= -2_147_483_648 and value <= 2_147_483_647,
       do: value

  defp wire_check_i32(value, field), do: wire_scalar_error(value, :i32, field)

  defp wire_pack_i32([v | rest], field, acc),
    do: wire_pack_i32(rest, field, <<acc::binary, wire_check_i32(v, field)::little-signed-32>>)

  defp wire_pack_i32([], _field, acc), do: acc

  defp wire_put_i32(b, slot, v), do: wire_field(b, slot, 4, <<v::little-signed-32>>)

  defp wire_add_i32(b, _slot, v, default) when v == default, do: b
  defp wire_add_i32(b, slot, v, _default), do: wire_put_i32(b, slot, v)

  defp wire_read_i64(buf, off) do
    <<_::binary-size(^off), v::little-signed-64, _::binary>> = buf
    v
  end

  defp wire_vec_i64(<<v::little-signed-64, rest::binary>>), do: [v | wire_vec_i64(rest)]
  defp wire_vec_i64(<<>>), do: []

  defp wire_check_i64(value, _field)
       when is_integer(value) and value >= -288_230_376_151_711_743 and
              value <= 288_230_376_151_711_743,
       do: value

  defp wire_check_i64(value, _field)
       when is_integer(value) and value >= -9_223_372_036_854_775_808 and
              value <= 9_223_372_036_854_775_807,
       do: value

  defp wire_check_i64(value, field), do: wire_scalar_error(value, :i64, field)

  defp wire_pack_i64([v | rest], field, acc),
    do: wire_pack_i64(rest, field, <<acc::binary, wire_check_i64(v, field)::little-signed-64>>)

  defp wire_pack_i64([], _field, acc), do: acc

  defp wire_put_i64(b, slot, v), do: wire_field(b, slot, 8, <<v::little-signed-64>>)

  defp wire_add_i64(b, _slot, v, default) when v == default, do: b
  defp wire_add_i64(b, slot, v, _default), do: wire_put_i64(b, slot, v)

  defp wire_limit_opts(buf, opts) do
    max_depth =
      case Keyword.get(opts, :max_depth, 64) do
        n when is_integer(n) and n >= 0 ->
          n

        other ->
          raise ArgumentError,
                ":max_depth must be a non-negative integer, got: " <> inspect(other)
      end

    budget =
      case Keyword.get(opts, :budget) do
        nil ->
          max(byte_size(buf), 1024)

        :infinity ->
          0x7FFFFFFFFFFFFFFF

        n when is_integer(n) and n >= 0 ->
          min(n, 0x7FFFFFFFFFFFFFFF)

        other ->
          raise ArgumentError,
                ":budget must be a non-negative integer or :infinity, got: " <> inspect(other)
      end

    {max_depth, budget}
  end

  defp wire_decode_limits(buf, []), do: {64, max(byte_size(buf), 1024)}

  defp wire_decode_limits(buf, opts) do
    {max_depth, budget} = wire_limit_opts(buf, opts)
    {max_depth, min(budget, 0x3FFFFFFFFFFFFFF)}
  end

  defp wire_charge_table(depth, budget) when depth > 0 and budget >= 4, do: budget - 4

  defp wire_charge_table(depth, _budget) when depth <= 0,
    do: throw({:flatbuf_limit, :depth_exceeded})

  defp wire_charge_table(_depth, _budget), do: throw({:flatbuf_limit, :budget_exceeded})

  defp wire_charge(budget, n) when n <= budget, do: budget - n
  defp wire_charge(_budget, _n), do: throw({:flatbuf_limit, :budget_exceeded})

  defp wire_scalar_error(value, kind, field) when is_integer(value),
    do: throw({:scalar_out_of_range, field, kind, value})

  defp wire_scalar_error(value, kind, field), do: throw({:invalid_scalar, field, kind, value})

  defp wire_check_bool(value, _field) when is_boolean(value), do: value
  defp wire_check_bool(value, field), do: throw({:invalid_scalar, field, :bool, value})

  defp wire_new_builder do
    %{bytes: [], size: 0, minalign: 1, current_object: nil, string_cache: %{}, vtables: %{}}
  end

  defp wire_to_binary(%{bytes: bytes}), do: IO.iodata_to_binary(bytes)

  defp wire_pad_to(pos, n) do
    case rem(pos, n) do
      0 -> 0
      r -> n - r
    end
  end

  defp wire_put(b, bin), do: %{b | bytes: [bin | b.bytes], size: b.size + byte_size(bin)}

  defp wire_pre_align(%{size: size, minalign: minalign} = b, len, n) do
    case wire_pad_to(size + len, n) do
      0 when n > minalign ->
        %{b | minalign: n}

      0 ->
        b

      pad ->
        %{
          b
          | bytes: [<<0::size(pad)-unit(8)>> | b.bytes],
            size: size + pad,
            minalign: max(minalign, n)
        }
    end
  end

  defp wire_field(b, slot, n, bin) do
    %{bytes: bytes, size: size, minalign: minalign, current_object: {start, slots}} = b

    case rem(size, n) do
      0 ->
        addr = size + byte_size(bin)

        %{
          b
          | bytes: [bin | bytes],
            size: addr,
            minalign: max(minalign, n),
            current_object: {start, [{slot, addr} | slots]}
        }

      r ->
        addr = size + n - r + byte_size(bin)

        %{
          b
          | bytes: [bin, <<0::size(n - r)-unit(8)>> | bytes],
            size: addr,
            minalign: max(minalign, n),
            current_object: {start, [{slot, addr} | slots]}
        }
    end
  end

  defp wire_put_bool(b, slot, v), do: wire_field(b, slot, 1, if(v, do: <<1>>, else: <<0>>))

  defp wire_add_bool(b, _slot, v, default) when v == default, do: b
  defp wire_add_bool(b, slot, v, _default), do: wire_put_bool(b, slot, v)

  defp wire_create_string(%{size: size, minalign: minalign} = b, str) when is_binary(str) do
    len = byte_size(str)
    pad = wire_pad_to(size + len + 1, 4)
    addr = size + pad + len + 5

    b = %{
      b
      | bytes: [<<len::little-32>>, str, <<0::size(pad + 1)-unit(8)>> | b.bytes],
        size: addr,
        minalign: max(minalign, 4)
    }

    {b, addr}
  end

  defp wire_create_vector(b, body, count, elem_size, elem_align) do
    total = count * elem_size
    b = b |> wire_pre_align(total, 4) |> wire_pre_align(total, elem_align)
    addr = b.size + total + 4
    {%{b | bytes: [<<count::little-32>>, body | b.bytes], size: addr}, addr}
  end

  defp wire_offset_vector(b, rev_addrs) do
    b = wire_pre_align(b, length(rev_addrs) * 4, 4)
    {body, count, size} = wire_offsets(rev_addrs, b.size, [], 0)
    addr = size + 4
    {%{b | bytes: [<<count::little-32>>, body | b.bytes], size: addr}, addr}
  end

  defp wire_offsets([addr | rest], size, acc, count),
    do: wire_offsets(rest, size + 4, [<<size + 4 - addr::little-32>> | acc], count + 1)

  defp wire_offsets([], size, acc, count), do: {acc, count, size}

  defp wire_start_table(%{current_object: nil} = b) do
    b = wire_pre_align(b, 0, 4)
    %{b | current_object: {b.size, []}}
  end

  defp wire_start_table(_b), do: raise(ArgumentError, "table already in progress")

  defp wire_add_field_offset(b, _slot, nil), do: b

  defp wire_add_field_offset(%{size: size} = b, slot, addr) do
    wire_field(b, slot, 4, <<size + wire_pad_to(size, 4) + 4 - addr::little-32>>)
  end

  defp wire_end_table(%{current_object: {start, slots}} = b) do
    b = wire_pre_align(b, 0, 4)
    s_addr = b.size + 4

    wire_write_table(
      b,
      [s_addr - start | wire_vt_offsets(:lists.keysort(1, slots), 4, s_addr)],
      s_addr
    )
  end

  defp wire_empty_table(%{current_object: nil} = b) do
    b = wire_pre_align(b, 0, 4)
    wire_write_table(b, [4], b.size + 4)
  end

  defp wire_write_table(b, vt, s_addr) do
    case b.vtables do
      %{^vt => v_addr} ->
        b = %{
          b
          | bytes: [<<v_addr - s_addr::little-signed-32>> | b.bytes],
            size: s_addr,
            current_object: nil
        }

        {b, s_addr}

      vtables ->
        vt_size = length(vt) * 2 + 2
        v_addr = s_addr + vt_size

        b = %{
          b
          | bytes: [
              <<vt_size::little-16>>,
              wire_vt_bytes(vt),
              <<vt_size::little-signed-32>> | b.bytes
            ],
            size: v_addr,
            minalign: max(b.minalign, 2),
            current_object: nil,
            vtables: Map.put(vtables, vt, v_addr)
        }

        {b, s_addr}
    end
  end

  defp wire_vt_offsets([{slot, addr} | rest], slot, s_addr),
    do: [s_addr - addr | wire_vt_offsets(rest, slot + 2, s_addr)]

  defp wire_vt_offsets([{slot, _addr} | _] = slots, next, s_addr) when slot > next,
    do: [0 | wire_vt_offsets(slots, next + 2, s_addr)]

  defp wire_vt_offsets([], _next, _s_addr), do: []

  defp wire_vt_bytes([v | rest]),
    do: [Bitwise.band(v, 0xFF), Bitwise.band(Bitwise.bsr(v, 8), 0xFF) | wire_vt_bytes(rest)]

  defp wire_vt_bytes([]), do: []

  defp wire_finish(b, root_addr, opts) do
    file_id = Keyword.get(opts, :file_identifier)
    size_prefix? = Keyword.get(opts, :size_prefix, false)

    total =
      4 +
        if(file_id, do: 4, else: 0) +
        if(size_prefix?, do: 4, else: 0)

    b = wire_pre_align(b, total, b.minalign)
    b = if file_id, do: wire_put(b, file_id), else: b
    b = wire_put(b, <<b.size + 4 - root_addr::little-32>>)
    if size_prefix?, do: wire_put(b, <<b.size::little-32>>), else: b
  end

  defp table__decode_at(@tag_binary, _buf, _pos, depth, budget) do
    budget = wire_charge_table(depth, budget)

    {%{}, budget}
  end

  defp table__decode_at(@tag_binary_view, _buf, _pos, depth, budget) do
    budget = wire_charge_table(depth, budget)

    {%{}, budget}
  end

  defp table__decode_at(@tag_body_compression, buf, pos, depth, budget) do
    budget = wire_charge_table(depth, budget)
    vt = pos - wire_read_i32(buf, pos)
    vs = wire_read_u16(buf, vt)

    v0 =
      case wire_vt_slot(buf, vt, vs, 4) do
        0 -> :LZ4_FRAME
        o -> compression_type_from_value(wire_read_i8(buf, pos + o))
      end

    v1 =
      case wire_vt_slot(buf, vt, vs, 6) do
        0 -> :BUFFER
        o -> body_compression_method_from_value(wire_read_i8(buf, pos + o))
      end

    {%{codec: v0, method: v1}, budget}
  end

  defp table__decode_at(@tag_bool, _buf, _pos, depth, budget) do
    budget = wire_charge_table(depth, budget)

    {%{}, budget}
  end

  defp table__decode_at(@tag_date, buf, pos, depth, budget) do
    budget = wire_charge_table(depth, budget)
    vt = pos - wire_read_i32(buf, pos)
    vs = wire_read_u16(buf, vt)

    v0 =
      case wire_vt_slot(buf, vt, vs, 4) do
        0 -> :MILLISECOND
        o -> date_unit_from_value(wire_read_i16(buf, pos + o))
      end

    {%{unit: v0}, budget}
  end

  defp table__decode_at(@tag_decimal, buf, pos, depth, budget) do
    budget = wire_charge_table(depth, budget)
    vt = pos - wire_read_i32(buf, pos)
    vs = wire_read_u16(buf, vt)

    v0 =
      case wire_vt_slot(buf, vt, vs, 4) do
        0 -> 0
        o -> wire_read_i32(buf, pos + o)
      end

    v1 =
      case wire_vt_slot(buf, vt, vs, 6) do
        0 -> 0
        o -> wire_read_i32(buf, pos + o)
      end

    v2 =
      case wire_vt_slot(buf, vt, vs, 8) do
        0 -> 128
        o -> wire_read_i32(buf, pos + o)
      end

    {%{precision: v0, scale: v1, bitWidth: v2}, budget}
  end

  defp table__decode_at(@tag_dictionary_batch, buf, pos, depth, budget) do
    budget = wire_charge_table(depth, budget)
    vt = pos - wire_read_i32(buf, pos)
    vs = wire_read_u16(buf, vt)
    depth = depth - 1

    v0 =
      case wire_vt_slot(buf, vt, vs, 4) do
        0 -> 0
        o -> wire_read_i64(buf, pos + o)
      end

    {v1, budget} =
      case wire_vt_slot(buf, vt, vs, 6) do
        0 ->
          {nil, budget}

        o ->
          table__decode_at(
            @tag_record_batch,
            buf,
            wire_follow_uoffset(buf, pos + o),
            depth,
            budget
          )
      end

    v2 =
      case wire_vt_slot(buf, vt, vs, 8) do
        0 -> false
        o -> wire_read_bool(buf, pos + o)
      end

    {%{id: v0, data: v1, isDelta: v2}, budget}
  end

  defp table__decode_at(@tag_dictionary_encoding, buf, pos, depth, budget) do
    budget = wire_charge_table(depth, budget)
    vt = pos - wire_read_i32(buf, pos)
    vs = wire_read_u16(buf, vt)
    depth = depth - 1

    v0 =
      case wire_vt_slot(buf, vt, vs, 4) do
        0 -> 0
        o -> wire_read_i64(buf, pos + o)
      end

    {v1, budget} =
      case wire_vt_slot(buf, vt, vs, 6) do
        0 -> {nil, budget}
        o -> table__decode_at(@tag_int, buf, wire_follow_uoffset(buf, pos + o), depth, budget)
      end

    v2 =
      case wire_vt_slot(buf, vt, vs, 8) do
        0 -> false
        o -> wire_read_bool(buf, pos + o)
      end

    v3 =
      case wire_vt_slot(buf, vt, vs, 10) do
        0 -> :DenseArray
        o -> dictionary_kind_from_value(wire_read_i16(buf, pos + o))
      end

    {%{id: v0, indexType: v1, isOrdered: v2, dictionaryKind: v3}, budget}
  end

  defp table__decode_at(@tag_duration, buf, pos, depth, budget) do
    budget = wire_charge_table(depth, budget)
    vt = pos - wire_read_i32(buf, pos)
    vs = wire_read_u16(buf, vt)

    v0 =
      case wire_vt_slot(buf, vt, vs, 4) do
        0 -> :MILLISECOND
        o -> time_unit_from_value(wire_read_i16(buf, pos + o))
      end

    {%{unit: v0}, budget}
  end

  defp table__decode_at(@tag_field, buf, pos, depth, budget) do
    budget = wire_charge_table(depth, budget)
    vt = pos - wire_read_i32(buf, pos)
    vs = wire_read_u16(buf, vt)
    depth = depth - 1

    v0 =
      case wire_vt_slot(buf, vt, vs, 4) do
        0 -> nil
        o -> wire_read_string_at(buf, wire_follow_uoffset(buf, pos + o))
      end

    v1 =
      case wire_vt_slot(buf, vt, vs, 6) do
        0 -> false
        o -> wire_read_bool(buf, pos + o)
      end

    {v2, budget} =
      case wire_vt_slot(buf, vt, vs, 8) do
        0 ->
          {nil, budget}

        type_o ->
          case wire_vt_slot(buf, vt, vs, 10) do
            0 ->
              {nil, budget}

            value_o ->
              type__decode_variant(
                buf,
                wire_read_u8(buf, pos + type_o),
                wire_follow_uoffset(buf, pos + value_o),
                depth,
                budget
              )
          end
      end

    {v3, budget} =
      case wire_vt_slot(buf, vt, vs, 12) do
        0 ->
          {nil, budget}

        o ->
          table__decode_at(
            @tag_dictionary_encoding,
            buf,
            wire_follow_uoffset(buf, pos + o),
            depth,
            budget
          )
      end

    {v4, budget} =
      case wire_vt_slot(buf, vt, vs, 14) do
        0 ->
          {[], budget}

        o ->
          abs = wire_follow_uoffset(buf, pos + o)
          count = wire_read_vector_count(buf, abs)

          if count == 0 do
            {[], budget}
          else
            budget = wire_charge(budget, count * 4)
            table__decode_vec(@tag_field, buf, abs + 4, count, depth, budget, [])
          end
      end

    {v5, budget} =
      case wire_vt_slot(buf, vt, vs, 16) do
        0 ->
          {[], budget}

        o ->
          abs = wire_follow_uoffset(buf, pos + o)
          count = wire_read_vector_count(buf, abs)

          if count == 0 do
            {[], budget}
          else
            budget = wire_charge(budget, count * 4)
            table__decode_vec(@tag_key_value, buf, abs + 4, count, depth, budget, [])
          end
      end

    {%{name: v0, nullable: v1, type: v2, dictionary: v3, children: v4, custom_metadata: v5},
     budget}
  end

  defp table__decode_at(@tag_fixed_size_binary, buf, pos, depth, budget) do
    budget = wire_charge_table(depth, budget)
    vt = pos - wire_read_i32(buf, pos)
    vs = wire_read_u16(buf, vt)

    v0 =
      case wire_vt_slot(buf, vt, vs, 4) do
        0 -> 0
        o -> wire_read_i32(buf, pos + o)
      end

    {%{byteWidth: v0}, budget}
  end

  defp table__decode_at(@tag_fixed_size_list, buf, pos, depth, budget) do
    budget = wire_charge_table(depth, budget)
    vt = pos - wire_read_i32(buf, pos)
    vs = wire_read_u16(buf, vt)

    v0 =
      case wire_vt_slot(buf, vt, vs, 4) do
        0 -> 0
        o -> wire_read_i32(buf, pos + o)
      end

    {%{listSize: v0}, budget}
  end

  defp table__decode_at(@tag_floating_point, buf, pos, depth, budget) do
    budget = wire_charge_table(depth, budget)
    vt = pos - wire_read_i32(buf, pos)
    vs = wire_read_u16(buf, vt)

    v0 =
      case wire_vt_slot(buf, vt, vs, 4) do
        0 -> :HALF
        o -> precision_from_value(wire_read_i16(buf, pos + o))
      end

    {%{precision: v0}, budget}
  end

  defp table__decode_at(@tag_int, buf, pos, depth, budget) do
    budget = wire_charge_table(depth, budget)
    vt = pos - wire_read_i32(buf, pos)
    vs = wire_read_u16(buf, vt)

    v0 =
      case wire_vt_slot(buf, vt, vs, 4) do
        0 -> 0
        o -> wire_read_i32(buf, pos + o)
      end

    v1 =
      case wire_vt_slot(buf, vt, vs, 6) do
        0 -> false
        o -> wire_read_bool(buf, pos + o)
      end

    {%{bitWidth: v0, is_signed: v1}, budget}
  end

  defp table__decode_at(@tag_interval, buf, pos, depth, budget) do
    budget = wire_charge_table(depth, budget)
    vt = pos - wire_read_i32(buf, pos)
    vs = wire_read_u16(buf, vt)

    v0 =
      case wire_vt_slot(buf, vt, vs, 4) do
        0 -> :YEAR_MONTH
        o -> interval_unit_from_value(wire_read_i16(buf, pos + o))
      end

    {%{unit: v0}, budget}
  end

  defp table__decode_at(@tag_key_value, buf, pos, depth, budget) do
    budget = wire_charge_table(depth, budget)
    vt = pos - wire_read_i32(buf, pos)
    vs = wire_read_u16(buf, vt)

    v0 =
      case wire_vt_slot(buf, vt, vs, 4) do
        0 -> nil
        o -> wire_read_string_at(buf, wire_follow_uoffset(buf, pos + o))
      end

    v1 =
      case wire_vt_slot(buf, vt, vs, 6) do
        0 -> nil
        o -> wire_read_string_at(buf, wire_follow_uoffset(buf, pos + o))
      end

    {%{key: v0, value: v1}, budget}
  end

  defp table__decode_at(@tag_large_binary, _buf, _pos, depth, budget) do
    budget = wire_charge_table(depth, budget)

    {%{}, budget}
  end

  defp table__decode_at(@tag_large_list, _buf, _pos, depth, budget) do
    budget = wire_charge_table(depth, budget)

    {%{}, budget}
  end

  defp table__decode_at(@tag_large_list_view, _buf, _pos, depth, budget) do
    budget = wire_charge_table(depth, budget)

    {%{}, budget}
  end

  defp table__decode_at(@tag_large_utf8, _buf, _pos, depth, budget) do
    budget = wire_charge_table(depth, budget)

    {%{}, budget}
  end

  defp table__decode_at(@tag_list, _buf, _pos, depth, budget) do
    budget = wire_charge_table(depth, budget)

    {%{}, budget}
  end

  defp table__decode_at(@tag_list_view, _buf, _pos, depth, budget) do
    budget = wire_charge_table(depth, budget)

    {%{}, budget}
  end

  defp table__decode_at(@tag_map, buf, pos, depth, budget) do
    budget = wire_charge_table(depth, budget)
    vt = pos - wire_read_i32(buf, pos)
    vs = wire_read_u16(buf, vt)

    v0 =
      case wire_vt_slot(buf, vt, vs, 4) do
        0 -> false
        o -> wire_read_bool(buf, pos + o)
      end

    {%{keysSorted: v0}, budget}
  end

  defp table__decode_at(@tag_message, buf, pos, depth, budget) do
    budget = wire_charge_table(depth, budget)
    vt = pos - wire_read_i32(buf, pos)
    vs = wire_read_u16(buf, vt)
    depth = depth - 1

    v0 =
      case wire_vt_slot(buf, vt, vs, 4) do
        0 -> :V1
        o -> metadata_version_from_value(wire_read_i16(buf, pos + o))
      end

    {v1, budget} =
      case wire_vt_slot(buf, vt, vs, 6) do
        0 ->
          {nil, budget}

        type_o ->
          case wire_vt_slot(buf, vt, vs, 8) do
            0 ->
              {nil, budget}

            value_o ->
              message_header__decode_variant(
                buf,
                wire_read_u8(buf, pos + type_o),
                wire_follow_uoffset(buf, pos + value_o),
                depth,
                budget
              )
          end
      end

    v2 =
      case wire_vt_slot(buf, vt, vs, 10) do
        0 -> 0
        o -> wire_read_i64(buf, pos + o)
      end

    {v3, budget} =
      case wire_vt_slot(buf, vt, vs, 12) do
        0 ->
          {[], budget}

        o ->
          abs = wire_follow_uoffset(buf, pos + o)
          count = wire_read_vector_count(buf, abs)

          if count == 0 do
            {[], budget}
          else
            budget = wire_charge(budget, count * 4)
            table__decode_vec(@tag_key_value, buf, abs + 4, count, depth, budget, [])
          end
      end

    {%{version: v0, header: v1, bodyLength: v2, custom_metadata: v3}, budget}
  end

  defp table__decode_at(@tag_null, _buf, _pos, depth, budget) do
    budget = wire_charge_table(depth, budget)

    {%{}, budget}
  end

  defp table__decode_at(@tag_record_batch, buf, pos, depth, budget) do
    budget = wire_charge_table(depth, budget)
    vt = pos - wire_read_i32(buf, pos)
    vs = wire_read_u16(buf, vt)
    depth = depth - 1

    v0 =
      case wire_vt_slot(buf, vt, vs, 4) do
        0 -> 0
        o -> wire_read_i64(buf, pos + o)
      end

    {v1, budget} =
      case wire_vt_slot(buf, vt, vs, 6) do
        0 ->
          {[], budget}

        o ->
          abs = wire_follow_uoffset(buf, pos + o)
          count = wire_read_vector_count(buf, abs)

          if count == 0 do
            {[], budget}
          else
            budget = wire_charge(budget, count * 16)
            {field_node__decode_vec(binary_part(buf, abs + 4, count * 16)), budget}
          end
      end

    {v2, budget} =
      case wire_vt_slot(buf, vt, vs, 8) do
        0 ->
          {[], budget}

        o ->
          abs = wire_follow_uoffset(buf, pos + o)
          count = wire_read_vector_count(buf, abs)

          if count == 0 do
            {[], budget}
          else
            budget = wire_charge(budget, count * 16)
            {buffer__decode_vec(binary_part(buf, abs + 4, count * 16)), budget}
          end
      end

    {v3, budget} =
      case wire_vt_slot(buf, vt, vs, 10) do
        0 ->
          {nil, budget}

        o ->
          table__decode_at(
            @tag_body_compression,
            buf,
            wire_follow_uoffset(buf, pos + o),
            depth,
            budget
          )
      end

    {v4, budget} =
      case wire_vt_slot(buf, vt, vs, 12) do
        0 ->
          {[], budget}

        o ->
          abs = wire_follow_uoffset(buf, pos + o)
          count = wire_read_vector_count(buf, abs)

          if count == 0 do
            {[], budget}
          else
            budget = wire_charge(budget, count * 8)
            {wire_vec_i64(binary_part(buf, abs + 4, count * 8)), budget}
          end
      end

    {%{length: v0, nodes: v1, buffers: v2, compression: v3, variadicBufferCounts: v4}, budget}
  end

  defp table__decode_at(@tag_run_end_encoded, _buf, _pos, depth, budget) do
    budget = wire_charge_table(depth, budget)

    {%{}, budget}
  end

  defp table__decode_at(@tag_schema, buf, pos, depth, budget) do
    budget = wire_charge_table(depth, budget)
    vt = pos - wire_read_i32(buf, pos)
    vs = wire_read_u16(buf, vt)
    depth = depth - 1

    v0 =
      case wire_vt_slot(buf, vt, vs, 4) do
        0 -> :Little
        o -> endianness_from_value(wire_read_i16(buf, pos + o))
      end

    {v1, budget} =
      case wire_vt_slot(buf, vt, vs, 6) do
        0 ->
          {[], budget}

        o ->
          abs = wire_follow_uoffset(buf, pos + o)
          count = wire_read_vector_count(buf, abs)

          if count == 0 do
            {[], budget}
          else
            budget = wire_charge(budget, count * 4)
            table__decode_vec(@tag_field, buf, abs + 4, count, depth, budget, [])
          end
      end

    {v2, budget} =
      case wire_vt_slot(buf, vt, vs, 8) do
        0 ->
          {[], budget}

        o ->
          abs = wire_follow_uoffset(buf, pos + o)
          count = wire_read_vector_count(buf, abs)

          if count == 0 do
            {[], budget}
          else
            budget = wire_charge(budget, count * 4)
            table__decode_vec(@tag_key_value, buf, abs + 4, count, depth, budget, [])
          end
      end

    {v3, budget} =
      case wire_vt_slot(buf, vt, vs, 10) do
        0 ->
          {[], budget}

        o ->
          abs = wire_follow_uoffset(buf, pos + o)
          count = wire_read_vector_count(buf, abs)

          if count == 0 do
            {[], budget}
          else
            budget = wire_charge(budget, count * 8)

            {Enum.map(wire_vec_i64(binary_part(buf, abs + 4, count * 8)), &feature_from_value/1),
             budget}
          end
      end

    {%{endianness: v0, fields: v1, custom_metadata: v2, features: v3}, budget}
  end

  defp table__decode_at(@tag_struct_, _buf, _pos, depth, budget) do
    budget = wire_charge_table(depth, budget)

    {%{}, budget}
  end

  defp table__decode_at(@tag_time, buf, pos, depth, budget) do
    budget = wire_charge_table(depth, budget)
    vt = pos - wire_read_i32(buf, pos)
    vs = wire_read_u16(buf, vt)

    v0 =
      case wire_vt_slot(buf, vt, vs, 4) do
        0 -> :MILLISECOND
        o -> time_unit_from_value(wire_read_i16(buf, pos + o))
      end

    v1 =
      case wire_vt_slot(buf, vt, vs, 6) do
        0 -> 32
        o -> wire_read_i32(buf, pos + o)
      end

    {%{unit: v0, bitWidth: v1}, budget}
  end

  defp table__decode_at(@tag_timestamp, buf, pos, depth, budget) do
    budget = wire_charge_table(depth, budget)
    vt = pos - wire_read_i32(buf, pos)
    vs = wire_read_u16(buf, vt)

    v0 =
      case wire_vt_slot(buf, vt, vs, 4) do
        0 -> :SECOND
        o -> time_unit_from_value(wire_read_i16(buf, pos + o))
      end

    v1 =
      case wire_vt_slot(buf, vt, vs, 6) do
        0 -> nil
        o -> wire_read_string_at(buf, wire_follow_uoffset(buf, pos + o))
      end

    {%{unit: v0, timezone: v1}, budget}
  end

  defp table__decode_at(@tag_union, buf, pos, depth, budget) do
    budget = wire_charge_table(depth, budget)
    vt = pos - wire_read_i32(buf, pos)
    vs = wire_read_u16(buf, vt)

    v0 =
      case wire_vt_slot(buf, vt, vs, 4) do
        0 -> :Sparse
        o -> union_mode_from_value(wire_read_i16(buf, pos + o))
      end

    {v1, budget} =
      case wire_vt_slot(buf, vt, vs, 6) do
        0 ->
          {[], budget}

        o ->
          abs = wire_follow_uoffset(buf, pos + o)
          count = wire_read_vector_count(buf, abs)

          if count == 0 do
            {[], budget}
          else
            budget = wire_charge(budget, count * 4)
            {wire_vec_i32(binary_part(buf, abs + 4, count * 4)), budget}
          end
      end

    {%{mode: v0, typeIds: v1}, budget}
  end

  defp table__decode_at(@tag_utf8, _buf, _pos, depth, budget) do
    budget = wire_charge_table(depth, budget)

    {%{}, budget}
  end

  defp table__decode_at(@tag_utf8_view, _buf, _pos, depth, budget) do
    budget = wire_charge_table(depth, budget)

    {%{}, budget}
  end

  defp table__decode_at(@tag_footer, buf, pos, depth, budget) do
    budget = wire_charge_table(depth, budget)
    vt = pos - wire_read_i32(buf, pos)
    vs = wire_read_u16(buf, vt)
    depth = depth - 1

    v0 =
      case wire_vt_slot(buf, vt, vs, 4) do
        0 -> :V1
        o -> metadata_version_from_value(wire_read_i16(buf, pos + o))
      end

    {v1, budget} =
      case wire_vt_slot(buf, vt, vs, 6) do
        0 -> {nil, budget}
        o -> table__decode_at(@tag_schema, buf, wire_follow_uoffset(buf, pos + o), depth, budget)
      end

    {v2, budget} =
      case wire_vt_slot(buf, vt, vs, 8) do
        0 ->
          {[], budget}

        o ->
          abs = wire_follow_uoffset(buf, pos + o)
          count = wire_read_vector_count(buf, abs)

          if count == 0 do
            {[], budget}
          else
            budget = wire_charge(budget, count * 24)
            {block__decode_vec(binary_part(buf, abs + 4, count * 24)), budget}
          end
      end

    {v3, budget} =
      case wire_vt_slot(buf, vt, vs, 10) do
        0 ->
          {[], budget}

        o ->
          abs = wire_follow_uoffset(buf, pos + o)
          count = wire_read_vector_count(buf, abs)

          if count == 0 do
            {[], budget}
          else
            budget = wire_charge(budget, count * 24)
            {block__decode_vec(binary_part(buf, abs + 4, count * 24)), budget}
          end
      end

    {v4, budget} =
      case wire_vt_slot(buf, vt, vs, 12) do
        0 ->
          {[], budget}

        o ->
          abs = wire_follow_uoffset(buf, pos + o)
          count = wire_read_vector_count(buf, abs)

          if count == 0 do
            {[], budget}
          else
            budget = wire_charge(budget, count * 4)
            table__decode_vec(@tag_key_value, buf, abs + 4, count, depth, budget, [])
          end
      end

    {%{version: v0, schema: v1, dictionaries: v2, recordBatches: v3, custom_metadata: v4}, budget}
  end

  defp table__build(@tag_binary, builder, value) when is_map(value) do
    wire_empty_table(builder)
  end

  defp table__build(@tag_binary_view, builder, value) when is_map(value) do
    wire_empty_table(builder)
  end

  defp table__build(@tag_body_compression, builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)

    b =
      case Map.get(value, :method, :BUFFER) do
        nil -> throw({:invalid_scalar, :method, :i8, nil})
        v -> wire_add_i8(b, 6, body_compression_method_value(v), 0)
      end

    b =
      case Map.get(value, :codec, :LZ4_FRAME) do
        nil -> throw({:invalid_scalar, :codec, :i8, nil})
        v -> wire_add_i8(b, 4, compression_type_value(v), 0)
      end

    wire_end_table(b)
  end

  defp table__build(@tag_bool, builder, value) when is_map(value) do
    wire_empty_table(builder)
  end

  defp table__build(@tag_date, builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)

    b =
      case Map.get(value, :unit, :MILLISECOND) do
        nil -> throw({:invalid_scalar, :unit, :i16, nil})
        v -> wire_add_i16(b, 4, date_unit_value(v), 1)
      end

    wire_end_table(b)
  end

  defp table__build(@tag_decimal, builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)
    b = wire_add_i32(b, 8, wire_check_i32(Map.get(value, :bitWidth, 128), :bitWidth), 128)
    b = wire_add_i32(b, 6, wire_check_i32(Map.get(value, :scale, 0), :scale), 0)
    b = wire_add_i32(b, 4, wire_check_i32(Map.get(value, :precision, 0), :precision), 0)
    wire_end_table(b)
  end

  defp table__build(@tag_dictionary_batch, builder, value) when is_map(value) do
    b = builder

    {b, addr_data} =
      case Map.get(value, :data) do
        nil -> {b, nil}
        v -> table__build(@tag_record_batch, b, v)
      end

    b = wire_start_table(b)
    b = wire_add_bool(b, 8, wire_check_bool(Map.get(value, :isDelta, false), :isDelta), false)
    b = wire_add_field_offset(b, 6, addr_data)
    b = wire_add_i64(b, 4, wire_check_i64(Map.get(value, :id, 0), :id), 0)
    wire_end_table(b)
  end

  defp table__build(@tag_dictionary_encoding, builder, value) when is_map(value) do
    b = builder

    {b, addr_indexType} =
      case Map.get(value, :indexType) do
        nil -> {b, nil}
        v -> table__build(@tag_int, b, v)
      end

    b = wire_start_table(b)

    b =
      case Map.get(value, :dictionaryKind, :DenseArray) do
        nil -> throw({:invalid_scalar, :dictionaryKind, :i16, nil})
        v -> wire_add_i16(b, 10, dictionary_kind_value(v), 0)
      end

    b = wire_add_bool(b, 8, wire_check_bool(Map.get(value, :isOrdered, false), :isOrdered), false)
    b = wire_add_field_offset(b, 6, addr_indexType)
    b = wire_add_i64(b, 4, wire_check_i64(Map.get(value, :id, 0), :id), 0)
    wire_end_table(b)
  end

  defp table__build(@tag_duration, builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)

    b =
      case Map.get(value, :unit, :MILLISECOND) do
        nil -> throw({:invalid_scalar, :unit, :i16, nil})
        v -> wire_add_i16(b, 4, time_unit_value(v), 1)
      end

    wire_end_table(b)
  end

  defp table__build(@tag_field, builder, value) when is_map(value) do
    b = builder

    {b, addr_name} =
      case Map.get(value, :name) do
        nil -> {b, nil}
        s when is_binary(s) -> wire_create_string(b, s)
      end

    {b, disc_type, addr_type} =
      case Map.get(value, :type) do
        nil ->
          {b, 0, nil}

        {variant_atom, variant_value} ->
          {b2, addr} = type__build_variant(b, variant_atom, variant_value)
          {b2, type__discriminator(variant_atom), addr}
      end

    {b, addr_dictionary} =
      case Map.get(value, :dictionary) do
        nil -> {b, nil}
        v -> table__build(@tag_dictionary_encoding, b, v)
      end

    {b, addr_children} =
      case Map.get(value, :children) do
        nil ->
          {b, nil}

        list when is_list(list) ->
          list = list
          {b, addrs} = table__build_vec(@tag_field, b, list, [])
          wire_offset_vector(b, addrs)
      end

    {b, addr_custom_metadata} =
      case Map.get(value, :custom_metadata) do
        nil ->
          {b, nil}

        list when is_list(list) ->
          list = list
          {b, addrs} = table__build_vec(@tag_key_value, b, list, [])
          wire_offset_vector(b, addrs)
      end

    b = wire_start_table(b)
    b = wire_add_field_offset(b, 16, addr_custom_metadata)
    b = wire_add_field_offset(b, 14, addr_children)
    b = wire_add_field_offset(b, 12, addr_dictionary)
    b = wire_add_field_offset(b, 10, addr_type)
    b = wire_add_u8(b, 8, disc_type, 0)
    b = wire_add_bool(b, 6, wire_check_bool(Map.get(value, :nullable, false), :nullable), false)
    b = wire_add_field_offset(b, 4, addr_name)
    wire_end_table(b)
  end

  defp table__build(@tag_fixed_size_binary, builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)
    b = wire_add_i32(b, 4, wire_check_i32(Map.get(value, :byteWidth, 0), :byteWidth), 0)
    wire_end_table(b)
  end

  defp table__build(@tag_fixed_size_list, builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)
    b = wire_add_i32(b, 4, wire_check_i32(Map.get(value, :listSize, 0), :listSize), 0)
    wire_end_table(b)
  end

  defp table__build(@tag_floating_point, builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)

    b =
      case Map.get(value, :precision, :HALF) do
        nil -> throw({:invalid_scalar, :precision, :i16, nil})
        v -> wire_add_i16(b, 4, precision_value(v), 0)
      end

    wire_end_table(b)
  end

  defp table__build(@tag_int, builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)
    b = wire_add_bool(b, 6, wire_check_bool(Map.get(value, :is_signed, false), :is_signed), false)
    b = wire_add_i32(b, 4, wire_check_i32(Map.get(value, :bitWidth, 0), :bitWidth), 0)
    wire_end_table(b)
  end

  defp table__build(@tag_interval, builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)

    b =
      case Map.get(value, :unit, :YEAR_MONTH) do
        nil -> throw({:invalid_scalar, :unit, :i16, nil})
        v -> wire_add_i16(b, 4, interval_unit_value(v), 0)
      end

    wire_end_table(b)
  end

  defp table__build(@tag_key_value, builder, value) when is_map(value) do
    b = builder

    {b, addr_key} =
      case Map.get(value, :key) do
        nil -> {b, nil}
        s when is_binary(s) -> wire_create_string(b, s)
      end

    {b, addr_value} =
      case Map.get(value, :value) do
        nil -> {b, nil}
        s when is_binary(s) -> wire_create_string(b, s)
      end

    b = wire_start_table(b)
    b = wire_add_field_offset(b, 6, addr_value)
    b = wire_add_field_offset(b, 4, addr_key)
    wire_end_table(b)
  end

  defp table__build(@tag_large_binary, builder, value) when is_map(value) do
    wire_empty_table(builder)
  end

  defp table__build(@tag_large_list, builder, value) when is_map(value) do
    wire_empty_table(builder)
  end

  defp table__build(@tag_large_list_view, builder, value) when is_map(value) do
    wire_empty_table(builder)
  end

  defp table__build(@tag_large_utf8, builder, value) when is_map(value) do
    wire_empty_table(builder)
  end

  defp table__build(@tag_list, builder, value) when is_map(value) do
    wire_empty_table(builder)
  end

  defp table__build(@tag_list_view, builder, value) when is_map(value) do
    wire_empty_table(builder)
  end

  defp table__build(@tag_map, builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)

    b =
      wire_add_bool(b, 4, wire_check_bool(Map.get(value, :keysSorted, false), :keysSorted), false)

    wire_end_table(b)
  end

  defp table__build(@tag_null, builder, value) when is_map(value) do
    wire_empty_table(builder)
  end

  defp table__build(@tag_record_batch, builder, value) when is_map(value) do
    b = builder

    {b, addr_nodes} =
      case Map.get(value, :nodes) do
        nil ->
          {b, nil}

        list when is_list(list) ->
          wire_create_vector(b, field_node__encode_vec(list), length(list), 16, 8)
      end

    {b, addr_buffers} =
      case Map.get(value, :buffers) do
        nil ->
          {b, nil}

        list when is_list(list) ->
          wire_create_vector(b, buffer__encode_vec(list), length(list), 16, 8)
      end

    {b, addr_compression} =
      case Map.get(value, :compression) do
        nil -> {b, nil}
        v -> table__build(@tag_body_compression, b, v)
      end

    {b, addr_variadicBufferCounts} =
      case Map.get(value, :variadicBufferCounts) do
        nil ->
          {b, nil}

        list when is_list(list) ->
          wire_create_vector(
            b,
            wire_pack_i64(list, :variadicBufferCounts, <<>>),
            length(list),
            8,
            8
          )
      end

    b = wire_start_table(b)
    b = wire_add_field_offset(b, 12, addr_variadicBufferCounts)
    b = wire_add_field_offset(b, 10, addr_compression)
    b = wire_add_field_offset(b, 8, addr_buffers)
    b = wire_add_field_offset(b, 6, addr_nodes)
    b = wire_add_i64(b, 4, wire_check_i64(Map.get(value, :length, 0), :length), 0)
    wire_end_table(b)
  end

  defp table__build(@tag_run_end_encoded, builder, value) when is_map(value) do
    wire_empty_table(builder)
  end

  defp table__build(@tag_schema, builder, value) when is_map(value) do
    b = builder

    {b, addr_fields} =
      case Map.get(value, :fields) do
        nil ->
          {b, nil}

        list when is_list(list) ->
          list = list
          {b, addrs} = table__build_vec(@tag_field, b, list, [])
          wire_offset_vector(b, addrs)
      end

    {b, addr_custom_metadata} =
      case Map.get(value, :custom_metadata) do
        nil ->
          {b, nil}

        list when is_list(list) ->
          list = list
          {b, addrs} = table__build_vec(@tag_key_value, b, list, [])
          wire_offset_vector(b, addrs)
      end

    {b, addr_features} =
      case Map.get(value, :features) do
        nil ->
          {b, nil}

        list when is_list(list) ->
          wire_create_vector(
            b,
            wire_pack_i64(Enum.map(list, &feature_value/1), :features, <<>>),
            length(list),
            8,
            8
          )
      end

    b = wire_start_table(b)
    b = wire_add_field_offset(b, 10, addr_features)
    b = wire_add_field_offset(b, 8, addr_custom_metadata)
    b = wire_add_field_offset(b, 6, addr_fields)

    b =
      case Map.get(value, :endianness, :Little) do
        nil -> throw({:invalid_scalar, :endianness, :i16, nil})
        v -> wire_add_i16(b, 4, endianness_value(v), 0)
      end

    wire_end_table(b)
  end

  defp table__build(@tag_struct_, builder, value) when is_map(value) do
    wire_empty_table(builder)
  end

  defp table__build(@tag_time, builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)
    b = wire_add_i32(b, 6, wire_check_i32(Map.get(value, :bitWidth, 32), :bitWidth), 32)

    b =
      case Map.get(value, :unit, :MILLISECOND) do
        nil -> throw({:invalid_scalar, :unit, :i16, nil})
        v -> wire_add_i16(b, 4, time_unit_value(v), 1)
      end

    wire_end_table(b)
  end

  defp table__build(@tag_timestamp, builder, value) when is_map(value) do
    b = builder

    {b, addr_timezone} =
      case Map.get(value, :timezone) do
        nil -> {b, nil}
        s when is_binary(s) -> wire_create_string(b, s)
      end

    b = wire_start_table(b)
    b = wire_add_field_offset(b, 6, addr_timezone)

    b =
      case Map.get(value, :unit, :SECOND) do
        nil -> throw({:invalid_scalar, :unit, :i16, nil})
        v -> wire_add_i16(b, 4, time_unit_value(v), 0)
      end

    wire_end_table(b)
  end

  defp table__build(@tag_union, builder, value) when is_map(value) do
    b = builder

    {b, addr_typeIds} =
      case Map.get(value, :typeIds) do
        nil ->
          {b, nil}

        list when is_list(list) ->
          wire_create_vector(b, wire_pack_i32(list, :typeIds, <<>>), length(list), 4, 4)
      end

    b = wire_start_table(b)
    b = wire_add_field_offset(b, 6, addr_typeIds)

    b =
      case Map.get(value, :mode, :Sparse) do
        nil -> throw({:invalid_scalar, :mode, :i16, nil})
        v -> wire_add_i16(b, 4, union_mode_value(v), 0)
      end

    wire_end_table(b)
  end

  defp table__build(@tag_utf8, builder, value) when is_map(value) do
    wire_empty_table(builder)
  end

  defp table__build(@tag_utf8_view, builder, value) when is_map(value) do
    wire_empty_table(builder)
  end

  defp table__decode_vec(@tag_field, _buf, _pos, 0, _depth, budget, acc),
    do: {:lists.reverse(acc), budget}

  defp table__decode_vec(@tag_field, buf, pos, count, depth, budget, acc) do
    {value, budget} =
      table__decode_at(@tag_field, buf, wire_follow_uoffset(buf, pos), depth, budget)

    table__decode_vec(@tag_field, buf, pos + 4, count - 1, depth, budget, [value | acc])
  end

  defp table__decode_vec(@tag_key_value, _buf, _pos, 0, _depth, budget, acc),
    do: {:lists.reverse(acc), budget}

  defp table__decode_vec(@tag_key_value, buf, pos, count, depth, budget, acc) do
    {value, budget} =
      table__decode_at(@tag_key_value, buf, wire_follow_uoffset(buf, pos), depth, budget)

    table__decode_vec(@tag_key_value, buf, pos + 4, count - 1, depth, budget, [value | acc])
  end

  defp table__build_vec(@tag_field, b, [item | rest], addrs) do
    {b, addr} = table__build(@tag_field, b, item)
    table__build_vec(@tag_field, b, rest, [addr | addrs])
  end

  defp table__build_vec(@tag_field, b, [], addrs), do: {b, addrs}

  defp table__build_vec(@tag_key_value, b, [item | rest], addrs) do
    {b, addr} = table__build(@tag_key_value, b, item)
    table__build_vec(@tag_key_value, b, rest, [addr | addrs])
  end

  defp table__build_vec(@tag_key_value, b, [], addrs), do: {b, addrs}
end
