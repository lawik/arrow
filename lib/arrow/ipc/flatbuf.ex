defmodule Arrow.Ipc.Flatbuf do
  @moduledoc false

  @compile {:inline,
            wire_read_u8: 2,
            wire_read_i8: 2,
            wire_read_u16: 2,
            wire_read_i16: 2,
            wire_read_u32: 2,
            wire_read_i32: 2,
            wire_read_i64: 2,
            wire_read_bool: 2,
            wire_follow_uoffset: 2}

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

  @type sparse_matrix_compressed_axis_t :: :Row | :Column

  @doc "Return the integer value of a variant."
  @spec sparse_matrix_compressed_axis_value(sparse_matrix_compressed_axis_t()) :: integer()
  def sparse_matrix_compressed_axis_value(:Row), do: 0
  def sparse_matrix_compressed_axis_value(:Column), do: 1

  @doc "Return the variant for an integer value, or `nil`."
  @spec sparse_matrix_compressed_axis_from_value(integer()) ::
          sparse_matrix_compressed_axis_t() | nil
  def sparse_matrix_compressed_axis_from_value(0), do: :Row
  def sparse_matrix_compressed_axis_from_value(1), do: :Column
  def sparse_matrix_compressed_axis_from_value(_), do: nil

  @doc "List all variants in declared order."
  @spec sparse_matrix_compressed_axis_values() :: [sparse_matrix_compressed_axis_t()]
  def sparse_matrix_compressed_axis_values, do: [:Row, :Column]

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

  @spec buffer__decode_at(binary(), non_neg_integer()) :: buffer_t()
  defp buffer__decode_at(buf, pos) do
    %{
      offset: wire_read_i64(buf, pos + 0),
      length: wire_read_i64(buf, pos + 8)
    }
  end

  @spec buffer__encode(buffer_t() | map()) :: binary()
  defp buffer__encode(value) do
    _ = value

    <<wire_check_scalar!(Map.get(value, :offset, 0), :i64, :offset)::little-signed-64,
      wire_check_scalar!(Map.get(value, :length, 0), :i64, :length)::little-signed-64>>
  end

  @type field_node_t :: %{length: integer(), null_count: integer()}

  @spec field_node__decode_at(binary(), non_neg_integer()) :: field_node_t()
  defp field_node__decode_at(buf, pos) do
    %{
      length: wire_read_i64(buf, pos + 0),
      null_count: wire_read_i64(buf, pos + 8)
    }
  end

  @spec field_node__encode(field_node_t() | map()) :: binary()
  defp field_node__encode(value) do
    _ = value

    <<wire_check_scalar!(Map.get(value, :length, 0), :i64, :length)::little-signed-64,
      wire_check_scalar!(Map.get(value, :null_count, 0), :i64, :null_count)::little-signed-64>>
  end

  @type message_header_t ::
          nil
          | {:Schema, schema_t()}
          | {:DictionaryBatch, dictionary_batch_t()}
          | {:RecordBatch, record_batch_t()}
          | {:Tensor, tensor_t()}
          | {:SparseTensor, sparse_tensor_t()}

  @spec message_header__discriminator(atom()) :: non_neg_integer()
  defp message_header__discriminator(:NONE), do: 0
  defp message_header__discriminator(:Schema), do: 1
  defp message_header__discriminator(:DictionaryBatch), do: 2
  defp message_header__discriminator(:RecordBatch), do: 3
  defp message_header__discriminator(:Tensor), do: 4
  defp message_header__discriminator(:SparseTensor), do: 5

  defp message_header__decode_variant(_buf, 0, _abs_pos, _depth, _budget), do: nil

  defp message_header__decode_variant(buf, 1, abs_pos, depth, budget),
    do: {:Schema, schema__decode_at(buf, abs_pos, depth, budget)}

  defp message_header__decode_variant(buf, 2, abs_pos, depth, budget),
    do: {:DictionaryBatch, dictionary_batch__decode_at(buf, abs_pos, depth, budget)}

  defp message_header__decode_variant(buf, 3, abs_pos, depth, budget),
    do: {:RecordBatch, record_batch__decode_at(buf, abs_pos, depth, budget)}

  defp message_header__decode_variant(buf, 4, abs_pos, depth, budget),
    do: {:Tensor, tensor__decode_at(buf, abs_pos, depth, budget)}

  defp message_header__decode_variant(buf, 5, abs_pos, depth, budget),
    do: {:SparseTensor, sparse_tensor__decode_at(buf, abs_pos, depth, budget)}

  defp message_header__decode_variant(_buf, disc, _abs_pos, _depth, _budget),
    do: {:unknown_variant, disc}

  defp message_header__build_variant(b, :NONE, _value), do: {b, nil}
  defp message_header__build_variant(b, :Schema, value), do: schema__build(b, value)

  defp message_header__build_variant(b, :DictionaryBatch, value),
    do: dictionary_batch__build(b, value)

  defp message_header__build_variant(b, :RecordBatch, value), do: record_batch__build(b, value)
  defp message_header__build_variant(b, :Tensor, value), do: tensor__build(b, value)
  defp message_header__build_variant(b, :SparseTensor, value), do: sparse_tensor__build(b, value)

  @type sparse_tensor_index_t ::
          nil
          | {:SparseTensorIndexCOO, sparse_tensor_index_coo_t()}
          | {:SparseMatrixIndexCSX, sparse_matrix_index_csx_t()}
          | {:SparseTensorIndexCSF, sparse_tensor_index_csf_t()}

  @spec sparse_tensor_index__discriminator(atom()) :: non_neg_integer()
  defp sparse_tensor_index__discriminator(:NONE), do: 0
  defp sparse_tensor_index__discriminator(:SparseTensorIndexCOO), do: 1
  defp sparse_tensor_index__discriminator(:SparseMatrixIndexCSX), do: 2
  defp sparse_tensor_index__discriminator(:SparseTensorIndexCSF), do: 3

  defp sparse_tensor_index__decode_variant(_buf, 0, _abs_pos, _depth, _budget), do: nil

  defp sparse_tensor_index__decode_variant(buf, 1, abs_pos, depth, budget),
    do: {:SparseTensorIndexCOO, sparse_tensor_index_coo__decode_at(buf, abs_pos, depth, budget)}

  defp sparse_tensor_index__decode_variant(buf, 2, abs_pos, depth, budget),
    do: {:SparseMatrixIndexCSX, sparse_matrix_index_csx__decode_at(buf, abs_pos, depth, budget)}

  defp sparse_tensor_index__decode_variant(buf, 3, abs_pos, depth, budget),
    do: {:SparseTensorIndexCSF, sparse_tensor_index_csf__decode_at(buf, abs_pos, depth, budget)}

  defp sparse_tensor_index__decode_variant(_buf, disc, _abs_pos, _depth, _budget),
    do: {:unknown_variant, disc}

  defp sparse_tensor_index__build_variant(b, :NONE, _value), do: {b, nil}

  defp sparse_tensor_index__build_variant(b, :SparseTensorIndexCOO, value),
    do: sparse_tensor_index_coo__build(b, value)

  defp sparse_tensor_index__build_variant(b, :SparseMatrixIndexCSX, value),
    do: sparse_matrix_index_csx__build(b, value)

  defp sparse_tensor_index__build_variant(b, :SparseTensorIndexCSF, value),
    do: sparse_tensor_index_csf__build(b, value)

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

  defp type__decode_variant(_buf, 0, _abs_pos, _depth, _budget), do: nil

  defp type__decode_variant(buf, 1, abs_pos, depth, budget),
    do: {:Null, null__decode_at(buf, abs_pos, depth, budget)}

  defp type__decode_variant(buf, 2, abs_pos, depth, budget),
    do: {:Int, int__decode_at(buf, abs_pos, depth, budget)}

  defp type__decode_variant(buf, 3, abs_pos, depth, budget),
    do: {:FloatingPoint, floating_point__decode_at(buf, abs_pos, depth, budget)}

  defp type__decode_variant(buf, 4, abs_pos, depth, budget),
    do: {:Binary, binary__decode_at(buf, abs_pos, depth, budget)}

  defp type__decode_variant(buf, 5, abs_pos, depth, budget),
    do: {:Utf8, utf8__decode_at(buf, abs_pos, depth, budget)}

  defp type__decode_variant(buf, 6, abs_pos, depth, budget),
    do: {:Bool, bool__decode_at(buf, abs_pos, depth, budget)}

  defp type__decode_variant(buf, 7, abs_pos, depth, budget),
    do: {:Decimal, decimal__decode_at(buf, abs_pos, depth, budget)}

  defp type__decode_variant(buf, 8, abs_pos, depth, budget),
    do: {:Date, date__decode_at(buf, abs_pos, depth, budget)}

  defp type__decode_variant(buf, 9, abs_pos, depth, budget),
    do: {:Time, time__decode_at(buf, abs_pos, depth, budget)}

  defp type__decode_variant(buf, 10, abs_pos, depth, budget),
    do: {:Timestamp, timestamp__decode_at(buf, abs_pos, depth, budget)}

  defp type__decode_variant(buf, 11, abs_pos, depth, budget),
    do: {:Interval, interval__decode_at(buf, abs_pos, depth, budget)}

  defp type__decode_variant(buf, 12, abs_pos, depth, budget),
    do: {:List, list__decode_at(buf, abs_pos, depth, budget)}

  defp type__decode_variant(buf, 13, abs_pos, depth, budget),
    do: {:Struct_, struct___decode_at(buf, abs_pos, depth, budget)}

  defp type__decode_variant(buf, 14, abs_pos, depth, budget),
    do: {:Union, union__decode_at(buf, abs_pos, depth, budget)}

  defp type__decode_variant(buf, 15, abs_pos, depth, budget),
    do: {:FixedSizeBinary, fixed_size_binary__decode_at(buf, abs_pos, depth, budget)}

  defp type__decode_variant(buf, 16, abs_pos, depth, budget),
    do: {:FixedSizeList, fixed_size_list__decode_at(buf, abs_pos, depth, budget)}

  defp type__decode_variant(buf, 17, abs_pos, depth, budget),
    do: {:Map, map__decode_at(buf, abs_pos, depth, budget)}

  defp type__decode_variant(buf, 18, abs_pos, depth, budget),
    do: {:Duration, duration__decode_at(buf, abs_pos, depth, budget)}

  defp type__decode_variant(buf, 19, abs_pos, depth, budget),
    do: {:LargeBinary, large_binary__decode_at(buf, abs_pos, depth, budget)}

  defp type__decode_variant(buf, 20, abs_pos, depth, budget),
    do: {:LargeUtf8, large_utf8__decode_at(buf, abs_pos, depth, budget)}

  defp type__decode_variant(buf, 21, abs_pos, depth, budget),
    do: {:LargeList, large_list__decode_at(buf, abs_pos, depth, budget)}

  defp type__decode_variant(buf, 22, abs_pos, depth, budget),
    do: {:RunEndEncoded, run_end_encoded__decode_at(buf, abs_pos, depth, budget)}

  defp type__decode_variant(buf, 23, abs_pos, depth, budget),
    do: {:BinaryView, binary_view__decode_at(buf, abs_pos, depth, budget)}

  defp type__decode_variant(buf, 24, abs_pos, depth, budget),
    do: {:Utf8View, utf8_view__decode_at(buf, abs_pos, depth, budget)}

  defp type__decode_variant(buf, 25, abs_pos, depth, budget),
    do: {:ListView, list_view__decode_at(buf, abs_pos, depth, budget)}

  defp type__decode_variant(buf, 26, abs_pos, depth, budget),
    do: {:LargeListView, large_list_view__decode_at(buf, abs_pos, depth, budget)}

  defp type__decode_variant(_buf, disc, _abs_pos, _depth, _budget), do: {:unknown_variant, disc}

  defp type__build_variant(b, :NONE, _value), do: {b, nil}
  defp type__build_variant(b, :Null, value), do: null__build(b, value)
  defp type__build_variant(b, :Int, value), do: int__build(b, value)
  defp type__build_variant(b, :FloatingPoint, value), do: floating_point__build(b, value)
  defp type__build_variant(b, :Binary, value), do: binary__build(b, value)
  defp type__build_variant(b, :Utf8, value), do: utf8__build(b, value)
  defp type__build_variant(b, :Bool, value), do: bool__build(b, value)
  defp type__build_variant(b, :Decimal, value), do: decimal__build(b, value)
  defp type__build_variant(b, :Date, value), do: date__build(b, value)
  defp type__build_variant(b, :Time, value), do: time__build(b, value)
  defp type__build_variant(b, :Timestamp, value), do: timestamp__build(b, value)
  defp type__build_variant(b, :Interval, value), do: interval__build(b, value)
  defp type__build_variant(b, :List, value), do: list__build(b, value)
  defp type__build_variant(b, :Struct_, value), do: struct___build(b, value)
  defp type__build_variant(b, :Union, value), do: union__build(b, value)
  defp type__build_variant(b, :FixedSizeBinary, value), do: fixed_size_binary__build(b, value)
  defp type__build_variant(b, :FixedSizeList, value), do: fixed_size_list__build(b, value)
  defp type__build_variant(b, :Map, value), do: map__build(b, value)
  defp type__build_variant(b, :Duration, value), do: duration__build(b, value)
  defp type__build_variant(b, :LargeBinary, value), do: large_binary__build(b, value)
  defp type__build_variant(b, :LargeUtf8, value), do: large_utf8__build(b, value)
  defp type__build_variant(b, :LargeList, value), do: large_list__build(b, value)
  defp type__build_variant(b, :RunEndEncoded, value), do: run_end_encoded__build(b, value)
  defp type__build_variant(b, :BinaryView, value), do: binary_view__build(b, value)
  defp type__build_variant(b, :Utf8View, value), do: utf8_view__build(b, value)
  defp type__build_variant(b, :ListView, value), do: list_view__build(b, value)
  defp type__build_variant(b, :LargeListView, value), do: large_list_view__build(b, value)

  @type binary_t :: %{}

  defp binary__decode_at(_buf, _pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{}
  end

  defp binary__build(builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)
    wire_end_table(b)
  end

  @type binary_view_t :: %{}

  defp binary_view__decode_at(_buf, _pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{}
  end

  defp binary_view__build(builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)
    wire_end_table(b)
  end

  @type body_compression_t :: %{
          codec: compression_type_t() | nil,
          method: body_compression_method_t() | nil
        }

  defp body_compression__decode_at(buf, pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{
      codec: body_compression__decode_field_codec(buf, pos),
      method: body_compression__decode_field_method(buf, pos)
    }
  end

  defp body_compression__build(builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)

    b =
      case Map.get(value, :method, :BUFFER) do
        nil ->
          throw({:invalid_scalar, :method, :i8, nil})

        v ->
          wire_add_field_scalar(
            b,
            6,
            wire_check_scalar!(body_compression_method_value(v), :i8, :method),
            0,
            &wire_push_i8/2
          )
      end

    b =
      case Map.get(value, :codec, :LZ4_FRAME) do
        nil ->
          throw({:invalid_scalar, :codec, :i8, nil})

        v ->
          wire_add_field_scalar(
            b,
            4,
            wire_check_scalar!(compression_type_value(v), :i8, :codec),
            0,
            &wire_push_i8/2
          )
      end

    wire_end_table(b)
  end

  defp body_compression__decode_field_codec(buf, pos) do
    case wire_read_vtable_field(buf, pos, 4) do
      0 -> :LZ4_FRAME
      o -> compression_type_from_value(wire_read_i8(buf, pos + o))
    end
  end

  defp body_compression__decode_field_method(buf, pos) do
    case wire_read_vtable_field(buf, pos, 6) do
      0 -> :BUFFER
      o -> body_compression_method_from_value(wire_read_i8(buf, pos + o))
    end
  end

  @type bool_t :: %{}

  defp bool__decode_at(_buf, _pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{}
  end

  defp bool__build(builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)
    wire_end_table(b)
  end

  @type date_t :: %{unit: date_unit_t() | nil}

  defp date__decode_at(buf, pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{
      unit: date__decode_field_unit(buf, pos)
    }
  end

  defp date__build(builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)

    b =
      case Map.get(value, :unit, :MILLISECOND) do
        nil ->
          throw({:invalid_scalar, :unit, :i16, nil})

        v ->
          wire_add_field_scalar(
            b,
            4,
            wire_check_scalar!(date_unit_value(v), :i16, :unit),
            1,
            &wire_push_i16/2
          )
      end

    wire_end_table(b)
  end

  defp date__decode_field_unit(buf, pos) do
    case wire_read_vtable_field(buf, pos, 4) do
      0 -> :MILLISECOND
      o -> date_unit_from_value(wire_read_i16(buf, pos + o))
    end
  end

  @type decimal_t :: %{
          precision: integer() | nil,
          scale: integer() | nil,
          bitWidth: integer() | nil
        }

  defp decimal__decode_at(buf, pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{
      precision: decimal__decode_field_precision(buf, pos),
      scale: decimal__decode_field_scale(buf, pos),
      bitWidth: decimal__decode_field_bitWidth(buf, pos)
    }
  end

  defp decimal__build(builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)

    b =
      wire_add_field_scalar(
        b,
        8,
        wire_check_scalar!(Map.get(value, :bitWidth, 128), :i32, :bitWidth),
        128,
        &wire_push_i32/2
      )

    b =
      wire_add_field_scalar(
        b,
        6,
        wire_check_scalar!(Map.get(value, :scale, 0), :i32, :scale),
        0,
        &wire_push_i32/2
      )

    b =
      wire_add_field_scalar(
        b,
        4,
        wire_check_scalar!(Map.get(value, :precision, 0), :i32, :precision),
        0,
        &wire_push_i32/2
      )

    wire_end_table(b)
  end

  defp decimal__decode_field_precision(buf, pos) do
    case wire_read_vtable_field(buf, pos, 4) do
      0 -> 0
      o -> wire_read_i32(buf, pos + o)
    end
  end

  defp decimal__decode_field_scale(buf, pos) do
    case wire_read_vtable_field(buf, pos, 6) do
      0 -> 0
      o -> wire_read_i32(buf, pos + o)
    end
  end

  defp decimal__decode_field_bitWidth(buf, pos) do
    case wire_read_vtable_field(buf, pos, 8) do
      0 -> 128
      o -> wire_read_i32(buf, pos + o)
    end
  end

  @type dictionary_batch_t :: %{
          id: integer() | nil,
          data: record_batch_t() | nil,
          isDelta: boolean()
        }

  defp dictionary_batch__decode_at(buf, pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{
      id: dictionary_batch__decode_field_id(buf, pos),
      data: dictionary_batch__decode_field_data(buf, pos, depth - 1, budget),
      isDelta: dictionary_batch__decode_field_isDelta(buf, pos)
    }
  end

  defp dictionary_batch__build(builder, value) when is_map(value) do
    b = builder

    {b, addr_data} =
      case Map.get(value, :data) do
        nil -> {b, nil}
        v -> record_batch__build(b, v)
      end

    b = wire_start_table(b)

    b =
      wire_add_field_scalar(
        b,
        8,
        wire_check_scalar!(Map.get(value, :isDelta, false), :bool, :isDelta),
        false,
        &wire_push_bool/2
      )

    b = wire_add_field_offset(b, 6, addr_data)

    b =
      wire_add_field_scalar(
        b,
        4,
        wire_check_scalar!(Map.get(value, :id, 0), :i64, :id),
        0,
        &wire_push_i64/2
      )

    wire_end_table(b)
  end

  defp dictionary_batch__decode_field_id(buf, pos) do
    case wire_read_vtable_field(buf, pos, 4) do
      0 -> 0
      o -> wire_read_i64(buf, pos + o)
    end
  end

  defp dictionary_batch__decode_field_data(buf, pos, depth, budget) do
    case wire_read_vtable_field(buf, pos, 6) do
      0 -> nil
      o -> record_batch__decode_at(buf, wire_follow_uoffset(buf, pos + o), depth, budget)
    end
  end

  defp dictionary_batch__decode_field_isDelta(buf, pos) do
    case wire_read_vtable_field(buf, pos, 8) do
      0 -> false
      o -> wire_read_bool(buf, pos + o)
    end
  end

  @type dictionary_encoding_t :: %{
          id: integer() | nil,
          indexType: int_t() | nil,
          isOrdered: boolean(),
          dictionaryKind: dictionary_kind_t() | nil
        }

  defp dictionary_encoding__decode_at(buf, pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{
      id: dictionary_encoding__decode_field_id(buf, pos),
      indexType: dictionary_encoding__decode_field_indexType(buf, pos, depth - 1, budget),
      isOrdered: dictionary_encoding__decode_field_isOrdered(buf, pos),
      dictionaryKind: dictionary_encoding__decode_field_dictionaryKind(buf, pos)
    }
  end

  defp dictionary_encoding__build(builder, value) when is_map(value) do
    b = builder

    {b, addr_indexType} =
      case Map.get(value, :indexType) do
        nil -> {b, nil}
        v -> int__build(b, v)
      end

    b = wire_start_table(b)

    b =
      case Map.get(value, :dictionaryKind, :DenseArray) do
        nil ->
          throw({:invalid_scalar, :dictionaryKind, :i16, nil})

        v ->
          wire_add_field_scalar(
            b,
            10,
            wire_check_scalar!(dictionary_kind_value(v), :i16, :dictionaryKind),
            0,
            &wire_push_i16/2
          )
      end

    b =
      wire_add_field_scalar(
        b,
        8,
        wire_check_scalar!(Map.get(value, :isOrdered, false), :bool, :isOrdered),
        false,
        &wire_push_bool/2
      )

    b = wire_add_field_offset(b, 6, addr_indexType)

    b =
      wire_add_field_scalar(
        b,
        4,
        wire_check_scalar!(Map.get(value, :id, 0), :i64, :id),
        0,
        &wire_push_i64/2
      )

    wire_end_table(b)
  end

  defp dictionary_encoding__decode_field_id(buf, pos) do
    case wire_read_vtable_field(buf, pos, 4) do
      0 -> 0
      o -> wire_read_i64(buf, pos + o)
    end
  end

  defp dictionary_encoding__decode_field_indexType(buf, pos, depth, budget) do
    case wire_read_vtable_field(buf, pos, 6) do
      0 -> nil
      o -> int__decode_at(buf, wire_follow_uoffset(buf, pos + o), depth, budget)
    end
  end

  defp dictionary_encoding__decode_field_isOrdered(buf, pos) do
    case wire_read_vtable_field(buf, pos, 8) do
      0 -> false
      o -> wire_read_bool(buf, pos + o)
    end
  end

  defp dictionary_encoding__decode_field_dictionaryKind(buf, pos) do
    case wire_read_vtable_field(buf, pos, 10) do
      0 -> :DenseArray
      o -> dictionary_kind_from_value(wire_read_i16(buf, pos + o))
    end
  end

  @type duration_t :: %{unit: time_unit_t() | nil}

  defp duration__decode_at(buf, pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{
      unit: duration__decode_field_unit(buf, pos)
    }
  end

  defp duration__build(builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)

    b =
      case Map.get(value, :unit, :MILLISECOND) do
        nil ->
          throw({:invalid_scalar, :unit, :i16, nil})

        v ->
          wire_add_field_scalar(
            b,
            4,
            wire_check_scalar!(time_unit_value(v), :i16, :unit),
            1,
            &wire_push_i16/2
          )
      end

    wire_end_table(b)
  end

  defp duration__decode_field_unit(buf, pos) do
    case wire_read_vtable_field(buf, pos, 4) do
      0 -> :MILLISECOND
      o -> time_unit_from_value(wire_read_i16(buf, pos + o))
    end
  end

  @type field_t :: %{
          name: String.t() | nil,
          nullable: boolean(),
          type: type_t(),
          dictionary: dictionary_encoding_t() | nil,
          children: [field_t() | nil],
          custom_metadata: [key_value_t() | nil]
        }

  defp field__decode_at(buf, pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{
      name: field__decode_field_name(buf, pos),
      nullable: field__decode_field_nullable(buf, pos),
      type: field__decode_field_type(buf, pos, depth - 1, budget),
      dictionary: field__decode_field_dictionary(buf, pos, depth - 1, budget),
      children: field__decode_field_children(buf, pos, depth - 1, budget),
      custom_metadata: field__decode_field_custom_metadata(buf, pos, depth - 1, budget)
    }
  end

  defp field__build(builder, value) when is_map(value) do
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
        v -> dictionary_encoding__build(b, v)
      end

    {b, addr_children} =
      case Map.get(value, :children) do
        nil ->
          {b, nil}

        list when is_list(list) ->
          list = list

          {addrs, b} =
            Enum.map_reduce(list, b, fn item, acc ->
              {acc2, a} = field__build(acc, item)
              {a, acc2}
            end)

          wire_create_offset_vector(b, addrs)
      end

    {b, addr_custom_metadata} =
      case Map.get(value, :custom_metadata) do
        nil ->
          {b, nil}

        list when is_list(list) ->
          list = list

          {addrs, b} =
            Enum.map_reduce(list, b, fn item, acc ->
              {acc2, a} = key_value__build(acc, item)
              {a, acc2}
            end)

          wire_create_offset_vector(b, addrs)
      end

    b = wire_start_table(b)
    b = wire_add_field_offset(b, 16, addr_custom_metadata)
    b = wire_add_field_offset(b, 14, addr_children)
    b = wire_add_field_offset(b, 12, addr_dictionary)
    b = wire_add_field_offset(b, 10, addr_type)
    b = wire_add_field_scalar(b, 8, disc_type, 0, &wire_push_u8/2)

    b =
      wire_add_field_scalar(
        b,
        6,
        wire_check_scalar!(Map.get(value, :nullable, false), :bool, :nullable),
        false,
        &wire_push_bool/2
      )

    b = wire_add_field_offset(b, 4, addr_name)
    wire_end_table(b)
  end

  defp field__decode_field_name(buf, pos) do
    case wire_read_vtable_field(buf, pos, 4) do
      0 -> nil
      o -> wire_read_string_at(buf, wire_follow_uoffset(buf, pos + o))
    end
  end

  defp field__decode_field_nullable(buf, pos) do
    case wire_read_vtable_field(buf, pos, 6) do
      0 -> false
      o -> wire_read_bool(buf, pos + o)
    end
  end

  defp field__decode_field_type(buf, pos, depth, budget) do
    case wire_read_vtable_field(buf, pos, 8) do
      0 ->
        nil

      type_o ->
        case wire_read_vtable_field(buf, pos, 10) do
          0 ->
            nil

          value_o ->
            disc = wire_read_u8(buf, pos + type_o)
            abs_pos = wire_follow_uoffset(buf, pos + value_o)
            type__decode_variant(buf, disc, abs_pos, depth, budget)
        end
    end
  end

  defp field__decode_field_dictionary(buf, pos, depth, budget) do
    case wire_read_vtable_field(buf, pos, 12) do
      0 -> nil
      o -> dictionary_encoding__decode_at(buf, wire_follow_uoffset(buf, pos + o), depth, budget)
    end
  end

  defp field__decode_field_children(buf, pos, depth, budget) do
    case wire_read_vtable_field(buf, pos, 14) do
      0 ->
        []

      o ->
        abs = wire_follow_uoffset(buf, pos + o)
        count = wire_read_vector_count(buf, abs)

        if count == 0 do
          []
        else
          wire_charge(budget, count * 4)

          for i <- 0..(count - 1) do
            field__decode_at(
              buf,
              wire_follow_uoffset(buf, wire_vector_elem_pos(abs, i, 4)),
              depth,
              budget
            )
          end
        end
    end
  end

  defp field__decode_field_custom_metadata(buf, pos, depth, budget) do
    case wire_read_vtable_field(buf, pos, 16) do
      0 ->
        []

      o ->
        abs = wire_follow_uoffset(buf, pos + o)
        count = wire_read_vector_count(buf, abs)

        if count == 0 do
          []
        else
          wire_charge(budget, count * 4)

          for i <- 0..(count - 1) do
            key_value__decode_at(
              buf,
              wire_follow_uoffset(buf, wire_vector_elem_pos(abs, i, 4)),
              depth,
              budget
            )
          end
        end
    end
  end

  @type fixed_size_binary_t :: %{byteWidth: integer() | nil}

  defp fixed_size_binary__decode_at(buf, pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{
      byteWidth: fixed_size_binary__decode_field_byteWidth(buf, pos)
    }
  end

  defp fixed_size_binary__build(builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)

    b =
      wire_add_field_scalar(
        b,
        4,
        wire_check_scalar!(Map.get(value, :byteWidth, 0), :i32, :byteWidth),
        0,
        &wire_push_i32/2
      )

    wire_end_table(b)
  end

  defp fixed_size_binary__decode_field_byteWidth(buf, pos) do
    case wire_read_vtable_field(buf, pos, 4) do
      0 -> 0
      o -> wire_read_i32(buf, pos + o)
    end
  end

  @type fixed_size_list_t :: %{listSize: integer() | nil}

  defp fixed_size_list__decode_at(buf, pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{
      listSize: fixed_size_list__decode_field_listSize(buf, pos)
    }
  end

  defp fixed_size_list__build(builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)

    b =
      wire_add_field_scalar(
        b,
        4,
        wire_check_scalar!(Map.get(value, :listSize, 0), :i32, :listSize),
        0,
        &wire_push_i32/2
      )

    wire_end_table(b)
  end

  defp fixed_size_list__decode_field_listSize(buf, pos) do
    case wire_read_vtable_field(buf, pos, 4) do
      0 -> 0
      o -> wire_read_i32(buf, pos + o)
    end
  end

  @type floating_point_t :: %{precision: precision_t() | nil}

  defp floating_point__decode_at(buf, pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{
      precision: floating_point__decode_field_precision(buf, pos)
    }
  end

  defp floating_point__build(builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)

    b =
      case Map.get(value, :precision, :HALF) do
        nil ->
          throw({:invalid_scalar, :precision, :i16, nil})

        v ->
          wire_add_field_scalar(
            b,
            4,
            wire_check_scalar!(precision_value(v), :i16, :precision),
            0,
            &wire_push_i16/2
          )
      end

    wire_end_table(b)
  end

  defp floating_point__decode_field_precision(buf, pos) do
    case wire_read_vtable_field(buf, pos, 4) do
      0 -> :HALF
      o -> precision_from_value(wire_read_i16(buf, pos + o))
    end
  end

  @type int_t :: %{bitWidth: integer() | nil, is_signed: boolean()}

  defp int__decode_at(buf, pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{
      bitWidth: int__decode_field_bitWidth(buf, pos),
      is_signed: int__decode_field_is_signed(buf, pos)
    }
  end

  defp int__build(builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)

    b =
      wire_add_field_scalar(
        b,
        6,
        wire_check_scalar!(Map.get(value, :is_signed, false), :bool, :is_signed),
        false,
        &wire_push_bool/2
      )

    b =
      wire_add_field_scalar(
        b,
        4,
        wire_check_scalar!(Map.get(value, :bitWidth, 0), :i32, :bitWidth),
        0,
        &wire_push_i32/2
      )

    wire_end_table(b)
  end

  defp int__decode_field_bitWidth(buf, pos) do
    case wire_read_vtable_field(buf, pos, 4) do
      0 -> 0
      o -> wire_read_i32(buf, pos + o)
    end
  end

  defp int__decode_field_is_signed(buf, pos) do
    case wire_read_vtable_field(buf, pos, 6) do
      0 -> false
      o -> wire_read_bool(buf, pos + o)
    end
  end

  @type interval_t :: %{unit: interval_unit_t() | nil}

  defp interval__decode_at(buf, pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{
      unit: interval__decode_field_unit(buf, pos)
    }
  end

  defp interval__build(builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)

    b =
      case Map.get(value, :unit, :YEAR_MONTH) do
        nil ->
          throw({:invalid_scalar, :unit, :i16, nil})

        v ->
          wire_add_field_scalar(
            b,
            4,
            wire_check_scalar!(interval_unit_value(v), :i16, :unit),
            0,
            &wire_push_i16/2
          )
      end

    wire_end_table(b)
  end

  defp interval__decode_field_unit(buf, pos) do
    case wire_read_vtable_field(buf, pos, 4) do
      0 -> :YEAR_MONTH
      o -> interval_unit_from_value(wire_read_i16(buf, pos + o))
    end
  end

  @type key_value_t :: %{key: String.t() | nil, value: String.t() | nil}

  defp key_value__decode_at(buf, pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{
      key: key_value__decode_field_key(buf, pos),
      value: key_value__decode_field_value(buf, pos)
    }
  end

  defp key_value__build(builder, value) when is_map(value) do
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

  defp key_value__decode_field_key(buf, pos) do
    case wire_read_vtable_field(buf, pos, 4) do
      0 -> nil
      o -> wire_read_string_at(buf, wire_follow_uoffset(buf, pos + o))
    end
  end

  defp key_value__decode_field_value(buf, pos) do
    case wire_read_vtable_field(buf, pos, 6) do
      0 -> nil
      o -> wire_read_string_at(buf, wire_follow_uoffset(buf, pos + o))
    end
  end

  @type large_binary_t :: %{}

  defp large_binary__decode_at(_buf, _pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{}
  end

  defp large_binary__build(builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)
    wire_end_table(b)
  end

  @type large_list_t :: %{}

  defp large_list__decode_at(_buf, _pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{}
  end

  defp large_list__build(builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)
    wire_end_table(b)
  end

  @type large_list_view_t :: %{}

  defp large_list_view__decode_at(_buf, _pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{}
  end

  defp large_list_view__build(builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)
    wire_end_table(b)
  end

  @type large_utf8_t :: %{}

  defp large_utf8__decode_at(_buf, _pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{}
  end

  defp large_utf8__build(builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)
    wire_end_table(b)
  end

  @type list_t :: %{}

  defp list__decode_at(_buf, _pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{}
  end

  defp list__build(builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)
    wire_end_table(b)
  end

  @type list_view_t :: %{}

  defp list_view__decode_at(_buf, _pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{}
  end

  defp list_view__build(builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)
    wire_end_table(b)
  end

  @type map_t :: %{keysSorted: boolean()}

  defp map__decode_at(buf, pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{
      keysSorted: map__decode_field_keysSorted(buf, pos)
    }
  end

  defp map__build(builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)

    b =
      wire_add_field_scalar(
        b,
        4,
        wire_check_scalar!(Map.get(value, :keysSorted, false), :bool, :keysSorted),
        false,
        &wire_push_bool/2
      )

    wire_end_table(b)
  end

  defp map__decode_field_keysSorted(buf, pos) do
    case wire_read_vtable_field(buf, pos, 4) do
      0 -> false
      o -> wire_read_bool(buf, pos + o)
    end
  end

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
    {depth, budget} = wire_limits(buf, opts)

    try do
      {:ok, message__decode_at(buf, wire_root_table_pos(buf), depth, budget)}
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
    end
  end

  defp message__decode_at(buf, pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{
      version: message__decode_field_version(buf, pos),
      header: message__decode_field_header(buf, pos, depth - 1, budget),
      bodyLength: message__decode_field_bodyLength(buf, pos),
      custom_metadata: message__decode_field_custom_metadata(buf, pos, depth - 1, budget)
    }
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

          {addrs, b} =
            Enum.map_reduce(list, b, fn item, acc ->
              {acc2, a} = key_value__build(acc, item)
              {a, acc2}
            end)

          wire_create_offset_vector(b, addrs)
      end

    b = wire_start_table(b)
    b = wire_add_field_offset(b, 12, addr_custom_metadata)

    b =
      wire_add_field_scalar(
        b,
        10,
        wire_check_scalar!(Map.get(value, :bodyLength, 0), :i64, :bodyLength),
        0,
        &wire_push_i64/2
      )

    b = wire_add_field_offset(b, 8, addr_header)
    b = wire_add_field_scalar(b, 6, disc_header, 0, &wire_push_u8/2)

    b =
      case Map.get(value, :version, :V1) do
        nil ->
          throw({:invalid_scalar, :version, :i16, nil})

        v ->
          wire_add_field_scalar(
            b,
            4,
            wire_check_scalar!(metadata_version_value(v), :i16, :version),
            0,
            &wire_push_i16/2
          )
      end

    wire_end_table(b)
  end

  defp message__decode_field_version(buf, pos) do
    case wire_read_vtable_field(buf, pos, 4) do
      0 -> :V1
      o -> metadata_version_from_value(wire_read_i16(buf, pos + o))
    end
  end

  defp message__decode_field_header(buf, pos, depth, budget) do
    case wire_read_vtable_field(buf, pos, 6) do
      0 ->
        nil

      type_o ->
        case wire_read_vtable_field(buf, pos, 8) do
          0 ->
            nil

          value_o ->
            disc = wire_read_u8(buf, pos + type_o)
            abs_pos = wire_follow_uoffset(buf, pos + value_o)
            message_header__decode_variant(buf, disc, abs_pos, depth, budget)
        end
    end
  end

  defp message__decode_field_bodyLength(buf, pos) do
    case wire_read_vtable_field(buf, pos, 10) do
      0 -> 0
      o -> wire_read_i64(buf, pos + o)
    end
  end

  defp message__decode_field_custom_metadata(buf, pos, depth, budget) do
    case wire_read_vtable_field(buf, pos, 12) do
      0 ->
        []

      o ->
        abs = wire_follow_uoffset(buf, pos + o)
        count = wire_read_vector_count(buf, abs)

        if count == 0 do
          []
        else
          wire_charge(budget, count * 4)

          for i <- 0..(count - 1) do
            key_value__decode_at(
              buf,
              wire_follow_uoffset(buf, wire_vector_elem_pos(abs, i, 4)),
              depth,
              budget
            )
          end
        end
    end
  end

  @type null_t :: %{}

  defp null__decode_at(_buf, _pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{}
  end

  defp null__build(builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)
    wire_end_table(b)
  end

  @type record_batch_t :: %{
          length: integer() | nil,
          nodes: [field_node_t() | nil],
          buffers: [buffer_t() | nil],
          compression: body_compression_t() | nil,
          variadicBufferCounts: [integer() | nil]
        }

  defp record_batch__decode_at(buf, pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{
      length: record_batch__decode_field_length(buf, pos),
      nodes: record_batch__decode_field_nodes(buf, pos, depth - 1, budget),
      buffers: record_batch__decode_field_buffers(buf, pos, depth - 1, budget),
      compression: record_batch__decode_field_compression(buf, pos, depth - 1, budget),
      variadicBufferCounts:
        record_batch__decode_field_variadicBufferCounts(buf, pos, depth - 1, budget)
    }
  end

  defp record_batch__build(builder, value) when is_map(value) do
    b = builder

    {b, addr_nodes} =
      case Map.get(value, :nodes) do
        nil ->
          {b, nil}

        list when is_list(list) ->
          count = length(list)
          b1 = wire_start_vector(b, count, 16, 8)

          b2 =
            list
            |> Enum.reverse()
            |> Enum.reduce(b1, fn item, acc ->
              acc = wire_align(acc, 8)
              bin = field_node__encode(item)
              %{acc | bytes: [bin | acc.bytes], size: acc.size + byte_size(bin)}
            end)

          wire_end_vector(b2, count)
      end

    {b, addr_buffers} =
      case Map.get(value, :buffers) do
        nil ->
          {b, nil}

        list when is_list(list) ->
          count = length(list)
          b1 = wire_start_vector(b, count, 16, 8)

          b2 =
            list
            |> Enum.reverse()
            |> Enum.reduce(b1, fn item, acc ->
              acc = wire_align(acc, 8)
              bin = buffer__encode(item)
              %{acc | bytes: [bin | acc.bytes], size: acc.size + byte_size(bin)}
            end)

          wire_end_vector(b2, count)
      end

    {b, addr_compression} =
      case Map.get(value, :compression) do
        nil -> {b, nil}
        v -> body_compression__build(b, v)
      end

    {b, addr_variadicBufferCounts} =
      case Map.get(value, :variadicBufferCounts) do
        nil ->
          {b, nil}

        list when is_list(list) ->
          list = Enum.map(list, &wire_check_scalar!(&1, :i64, :variadicBufferCounts))
          wire_create_scalar_vector(b, list, 8, 8, &wire_push_i64/2)
      end

    b = wire_start_table(b)
    b = wire_add_field_offset(b, 12, addr_variadicBufferCounts)
    b = wire_add_field_offset(b, 10, addr_compression)
    b = wire_add_field_offset(b, 8, addr_buffers)
    b = wire_add_field_offset(b, 6, addr_nodes)

    b =
      wire_add_field_scalar(
        b,
        4,
        wire_check_scalar!(Map.get(value, :length, 0), :i64, :length),
        0,
        &wire_push_i64/2
      )

    wire_end_table(b)
  end

  defp record_batch__decode_field_length(buf, pos) do
    case wire_read_vtable_field(buf, pos, 4) do
      0 -> 0
      o -> wire_read_i64(buf, pos + o)
    end
  end

  defp record_batch__decode_field_nodes(buf, pos, _depth, budget) do
    case wire_read_vtable_field(buf, pos, 6) do
      0 ->
        []

      o ->
        abs = wire_follow_uoffset(buf, pos + o)
        count = wire_read_vector_count(buf, abs)

        if count == 0 do
          []
        else
          wire_charge(budget, count * 16)

          for i <- 0..(count - 1) do
            field_node__decode_at(buf, wire_vector_elem_pos(abs, i, 16))
          end
        end
    end
  end

  defp record_batch__decode_field_buffers(buf, pos, _depth, budget) do
    case wire_read_vtable_field(buf, pos, 8) do
      0 ->
        []

      o ->
        abs = wire_follow_uoffset(buf, pos + o)
        count = wire_read_vector_count(buf, abs)

        if count == 0 do
          []
        else
          wire_charge(budget, count * 16)

          for i <- 0..(count - 1) do
            buffer__decode_at(buf, wire_vector_elem_pos(abs, i, 16))
          end
        end
    end
  end

  defp record_batch__decode_field_compression(buf, pos, depth, budget) do
    case wire_read_vtable_field(buf, pos, 10) do
      0 -> nil
      o -> body_compression__decode_at(buf, wire_follow_uoffset(buf, pos + o), depth, budget)
    end
  end

  defp record_batch__decode_field_variadicBufferCounts(buf, pos, _depth, budget) do
    case wire_read_vtable_field(buf, pos, 12) do
      0 ->
        []

      o ->
        abs = wire_follow_uoffset(buf, pos + o)
        count = wire_read_vector_count(buf, abs)

        if count == 0 do
          []
        else
          wire_charge(budget, count * 8)

          for i <- 0..(count - 1) do
            wire_read_i64(buf, wire_vector_elem_pos(abs, i, 8))
          end
        end
    end
  end

  @type run_end_encoded_t :: %{}

  defp run_end_encoded__decode_at(_buf, _pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{}
  end

  defp run_end_encoded__build(builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)
    wire_end_table(b)
  end

  @type schema_t :: %{
          endianness: endianness_t() | nil,
          fields: [field_t() | nil],
          custom_metadata: [key_value_t() | nil],
          features: [feature_t() | nil]
        }

  defp schema__decode_at(buf, pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{
      endianness: schema__decode_field_endianness(buf, pos),
      fields: schema__decode_field_fields(buf, pos, depth - 1, budget),
      custom_metadata: schema__decode_field_custom_metadata(buf, pos, depth - 1, budget),
      features: schema__decode_field_features(buf, pos, depth - 1, budget)
    }
  end

  defp schema__build(builder, value) when is_map(value) do
    b = builder

    {b, addr_fields} =
      case Map.get(value, :fields) do
        nil ->
          {b, nil}

        list when is_list(list) ->
          list = list

          {addrs, b} =
            Enum.map_reduce(list, b, fn item, acc ->
              {acc2, a} = field__build(acc, item)
              {a, acc2}
            end)

          wire_create_offset_vector(b, addrs)
      end

    {b, addr_custom_metadata} =
      case Map.get(value, :custom_metadata) do
        nil ->
          {b, nil}

        list when is_list(list) ->
          list = list

          {addrs, b} =
            Enum.map_reduce(list, b, fn item, acc ->
              {acc2, a} = key_value__build(acc, item)
              {a, acc2}
            end)

          wire_create_offset_vector(b, addrs)
      end

    {b, addr_features} =
      case Map.get(value, :features) do
        nil ->
          {b, nil}

        list when is_list(list) ->
          ints =
            Enum.map(list, &wire_check_scalar!(feature_value(&1), :i64, :features))

          wire_create_scalar_vector(b, ints, 8, 8, &wire_push_i64/2)
      end

    b = wire_start_table(b)
    b = wire_add_field_offset(b, 10, addr_features)
    b = wire_add_field_offset(b, 8, addr_custom_metadata)
    b = wire_add_field_offset(b, 6, addr_fields)

    b =
      case Map.get(value, :endianness, :Little) do
        nil ->
          throw({:invalid_scalar, :endianness, :i16, nil})

        v ->
          wire_add_field_scalar(
            b,
            4,
            wire_check_scalar!(endianness_value(v), :i16, :endianness),
            0,
            &wire_push_i16/2
          )
      end

    wire_end_table(b)
  end

  defp schema__decode_field_endianness(buf, pos) do
    case wire_read_vtable_field(buf, pos, 4) do
      0 -> :Little
      o -> endianness_from_value(wire_read_i16(buf, pos + o))
    end
  end

  defp schema__decode_field_fields(buf, pos, depth, budget) do
    case wire_read_vtable_field(buf, pos, 6) do
      0 ->
        []

      o ->
        abs = wire_follow_uoffset(buf, pos + o)
        count = wire_read_vector_count(buf, abs)

        if count == 0 do
          []
        else
          wire_charge(budget, count * 4)

          for i <- 0..(count - 1) do
            field__decode_at(
              buf,
              wire_follow_uoffset(buf, wire_vector_elem_pos(abs, i, 4)),
              depth,
              budget
            )
          end
        end
    end
  end

  defp schema__decode_field_custom_metadata(buf, pos, depth, budget) do
    case wire_read_vtable_field(buf, pos, 8) do
      0 ->
        []

      o ->
        abs = wire_follow_uoffset(buf, pos + o)
        count = wire_read_vector_count(buf, abs)

        if count == 0 do
          []
        else
          wire_charge(budget, count * 4)

          for i <- 0..(count - 1) do
            key_value__decode_at(
              buf,
              wire_follow_uoffset(buf, wire_vector_elem_pos(abs, i, 4)),
              depth,
              budget
            )
          end
        end
    end
  end

  defp schema__decode_field_features(buf, pos, _depth, budget) do
    case wire_read_vtable_field(buf, pos, 10) do
      0 ->
        []

      o ->
        abs = wire_follow_uoffset(buf, pos + o)
        count = wire_read_vector_count(buf, abs)

        if count == 0 do
          []
        else
          wire_charge(budget, count * 8)

          for i <- 0..(count - 1) do
            feature_from_value(wire_read_i64(buf, wire_vector_elem_pos(abs, i, 8)))
          end
        end
    end
  end

  @type sparse_matrix_index_csx_t :: %{
          compressedAxis: sparse_matrix_compressed_axis_t() | nil,
          indptrType: int_t() | nil,
          indptrBuffer: buffer_t() | nil,
          indicesType: int_t() | nil,
          indicesBuffer: buffer_t() | nil
        }

  defp sparse_matrix_index_csx__decode_at(buf, pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{
      compressedAxis: sparse_matrix_index_csx__decode_field_compressedAxis(buf, pos),
      indptrType: sparse_matrix_index_csx__decode_field_indptrType(buf, pos, depth - 1, budget),
      indptrBuffer: sparse_matrix_index_csx__decode_field_indptrBuffer(buf, pos),
      indicesType: sparse_matrix_index_csx__decode_field_indicesType(buf, pos, depth - 1, budget),
      indicesBuffer: sparse_matrix_index_csx__decode_field_indicesBuffer(buf, pos)
    }
  end

  defp sparse_matrix_index_csx__build(builder, value) when is_map(value) do
    Enum.each([:indptrType, :indptrBuffer, :indicesType, :indicesBuffer], fn name ->
      case Map.get(value, name) do
        nil -> throw({:flatbuf_required, name})
        _ -> :ok
      end
    end)

    b = builder

    {b, addr_indptrType} =
      case Map.get(value, :indptrType) do
        nil -> {b, nil}
        v -> int__build(b, v)
      end

    {b, addr_indicesType} =
      case Map.get(value, :indicesType) do
        nil -> {b, nil}
        v -> int__build(b, v)
      end

    b = wire_start_table(b)

    b =
      case Map.get(value, :indicesBuffer) do
        nil -> b
        v -> wire_add_field_struct(b, 12, buffer__encode(v), 8)
      end

    b = wire_add_field_offset(b, 10, addr_indicesType)

    b =
      case Map.get(value, :indptrBuffer) do
        nil -> b
        v -> wire_add_field_struct(b, 8, buffer__encode(v), 8)
      end

    b = wire_add_field_offset(b, 6, addr_indptrType)

    b =
      case Map.get(value, :compressedAxis, :Row) do
        nil ->
          throw({:invalid_scalar, :compressedAxis, :i16, nil})

        v ->
          wire_add_field_scalar(
            b,
            4,
            wire_check_scalar!(sparse_matrix_compressed_axis_value(v), :i16, :compressedAxis),
            0,
            &wire_push_i16/2
          )
      end

    wire_end_table(b)
  end

  defp sparse_matrix_index_csx__decode_field_compressedAxis(buf, pos) do
    case wire_read_vtable_field(buf, pos, 4) do
      0 -> :Row
      o -> sparse_matrix_compressed_axis_from_value(wire_read_i16(buf, pos + o))
    end
  end

  defp sparse_matrix_index_csx__decode_field_indptrType(buf, pos, depth, budget) do
    case wire_read_vtable_field(buf, pos, 6) do
      0 -> nil
      o -> int__decode_at(buf, wire_follow_uoffset(buf, pos + o), depth, budget)
    end
  end

  defp sparse_matrix_index_csx__decode_field_indptrBuffer(buf, pos) do
    case wire_read_vtable_field(buf, pos, 8) do
      0 -> nil
      o -> buffer__decode_at(buf, pos + o)
    end
  end

  defp sparse_matrix_index_csx__decode_field_indicesType(buf, pos, depth, budget) do
    case wire_read_vtable_field(buf, pos, 10) do
      0 -> nil
      o -> int__decode_at(buf, wire_follow_uoffset(buf, pos + o), depth, budget)
    end
  end

  defp sparse_matrix_index_csx__decode_field_indicesBuffer(buf, pos) do
    case wire_read_vtable_field(buf, pos, 12) do
      0 -> nil
      o -> buffer__decode_at(buf, pos + o)
    end
  end

  @type sparse_tensor_t :: %{
          type: type_t(),
          shape: [tensor_dim_t() | nil],
          non_zero_length: integer() | nil,
          sparseIndex: sparse_tensor_index_t(),
          data: buffer_t() | nil
        }

  defp sparse_tensor__decode_at(buf, pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{
      type: sparse_tensor__decode_field_type(buf, pos, depth - 1, budget),
      shape: sparse_tensor__decode_field_shape(buf, pos, depth - 1, budget),
      non_zero_length: sparse_tensor__decode_field_non_zero_length(buf, pos),
      sparseIndex: sparse_tensor__decode_field_sparseIndex(buf, pos, depth - 1, budget),
      data: sparse_tensor__decode_field_data(buf, pos)
    }
  end

  defp sparse_tensor__build(builder, value) when is_map(value) do
    Enum.each([:type, :shape, :sparseIndex, :data], fn name ->
      case Map.get(value, name) do
        nil -> throw({:flatbuf_required, name})
        _ -> :ok
      end
    end)

    b = builder

    {b, disc_type, addr_type} =
      case Map.get(value, :type) do
        nil ->
          {b, 0, nil}

        {variant_atom, variant_value} ->
          {b2, addr} = type__build_variant(b, variant_atom, variant_value)
          {b2, type__discriminator(variant_atom), addr}
      end

    {b, addr_shape} =
      case Map.get(value, :shape) do
        nil ->
          {b, nil}

        list when is_list(list) ->
          list = list

          {addrs, b} =
            Enum.map_reduce(list, b, fn item, acc ->
              {acc2, a} = tensor_dim__build(acc, item)
              {a, acc2}
            end)

          wire_create_offset_vector(b, addrs)
      end

    {b, disc_sparseIndex, addr_sparseIndex} =
      case Map.get(value, :sparseIndex) do
        nil ->
          {b, 0, nil}

        {variant_atom, variant_value} ->
          {b2, addr} = sparse_tensor_index__build_variant(b, variant_atom, variant_value)
          {b2, sparse_tensor_index__discriminator(variant_atom), addr}
      end

    b = wire_start_table(b)

    b =
      case Map.get(value, :data) do
        nil -> b
        v -> wire_add_field_struct(b, 16, buffer__encode(v), 8)
      end

    b = wire_add_field_offset(b, 14, addr_sparseIndex)
    b = wire_add_field_scalar(b, 12, disc_sparseIndex, 0, &wire_push_u8/2)

    b =
      wire_add_field_scalar(
        b,
        10,
        wire_check_scalar!(Map.get(value, :non_zero_length, 0), :i64, :non_zero_length),
        0,
        &wire_push_i64/2
      )

    b = wire_add_field_offset(b, 8, addr_shape)
    b = wire_add_field_offset(b, 6, addr_type)
    b = wire_add_field_scalar(b, 4, disc_type, 0, &wire_push_u8/2)
    wire_end_table(b)
  end

  defp sparse_tensor__decode_field_type(buf, pos, depth, budget) do
    case wire_read_vtable_field(buf, pos, 4) do
      0 ->
        nil

      type_o ->
        case wire_read_vtable_field(buf, pos, 6) do
          0 ->
            nil

          value_o ->
            disc = wire_read_u8(buf, pos + type_o)
            abs_pos = wire_follow_uoffset(buf, pos + value_o)
            type__decode_variant(buf, disc, abs_pos, depth, budget)
        end
    end
  end

  defp sparse_tensor__decode_field_shape(buf, pos, depth, budget) do
    case wire_read_vtable_field(buf, pos, 8) do
      0 ->
        []

      o ->
        abs = wire_follow_uoffset(buf, pos + o)
        count = wire_read_vector_count(buf, abs)

        if count == 0 do
          []
        else
          wire_charge(budget, count * 4)

          for i <- 0..(count - 1) do
            tensor_dim__decode_at(
              buf,
              wire_follow_uoffset(buf, wire_vector_elem_pos(abs, i, 4)),
              depth,
              budget
            )
          end
        end
    end
  end

  defp sparse_tensor__decode_field_non_zero_length(buf, pos) do
    case wire_read_vtable_field(buf, pos, 10) do
      0 -> 0
      o -> wire_read_i64(buf, pos + o)
    end
  end

  defp sparse_tensor__decode_field_sparseIndex(buf, pos, depth, budget) do
    case wire_read_vtable_field(buf, pos, 12) do
      0 ->
        nil

      type_o ->
        case wire_read_vtable_field(buf, pos, 14) do
          0 ->
            nil

          value_o ->
            disc = wire_read_u8(buf, pos + type_o)
            abs_pos = wire_follow_uoffset(buf, pos + value_o)
            sparse_tensor_index__decode_variant(buf, disc, abs_pos, depth, budget)
        end
    end
  end

  defp sparse_tensor__decode_field_data(buf, pos) do
    case wire_read_vtable_field(buf, pos, 16) do
      0 -> nil
      o -> buffer__decode_at(buf, pos + o)
    end
  end

  @type sparse_tensor_index_coo_t :: %{
          indicesType: int_t() | nil,
          indicesStrides: [integer() | nil],
          indicesBuffer: buffer_t() | nil,
          isCanonical: boolean()
        }

  defp sparse_tensor_index_coo__decode_at(buf, pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{
      indicesType: sparse_tensor_index_coo__decode_field_indicesType(buf, pos, depth - 1, budget),
      indicesStrides:
        sparse_tensor_index_coo__decode_field_indicesStrides(buf, pos, depth - 1, budget),
      indicesBuffer: sparse_tensor_index_coo__decode_field_indicesBuffer(buf, pos),
      isCanonical: sparse_tensor_index_coo__decode_field_isCanonical(buf, pos)
    }
  end

  defp sparse_tensor_index_coo__build(builder, value) when is_map(value) do
    Enum.each([:indicesType, :indicesBuffer], fn name ->
      case Map.get(value, name) do
        nil -> throw({:flatbuf_required, name})
        _ -> :ok
      end
    end)

    b = builder

    {b, addr_indicesType} =
      case Map.get(value, :indicesType) do
        nil -> {b, nil}
        v -> int__build(b, v)
      end

    {b, addr_indicesStrides} =
      case Map.get(value, :indicesStrides) do
        nil ->
          {b, nil}

        list when is_list(list) ->
          list = Enum.map(list, &wire_check_scalar!(&1, :i64, :indicesStrides))
          wire_create_scalar_vector(b, list, 8, 8, &wire_push_i64/2)
      end

    b = wire_start_table(b)

    b =
      wire_add_field_scalar(
        b,
        10,
        wire_check_scalar!(Map.get(value, :isCanonical, false), :bool, :isCanonical),
        false,
        &wire_push_bool/2
      )

    b =
      case Map.get(value, :indicesBuffer) do
        nil -> b
        v -> wire_add_field_struct(b, 8, buffer__encode(v), 8)
      end

    b = wire_add_field_offset(b, 6, addr_indicesStrides)
    b = wire_add_field_offset(b, 4, addr_indicesType)
    wire_end_table(b)
  end

  defp sparse_tensor_index_coo__decode_field_indicesType(buf, pos, depth, budget) do
    case wire_read_vtable_field(buf, pos, 4) do
      0 -> nil
      o -> int__decode_at(buf, wire_follow_uoffset(buf, pos + o), depth, budget)
    end
  end

  defp sparse_tensor_index_coo__decode_field_indicesStrides(buf, pos, _depth, budget) do
    case wire_read_vtable_field(buf, pos, 6) do
      0 ->
        []

      o ->
        abs = wire_follow_uoffset(buf, pos + o)
        count = wire_read_vector_count(buf, abs)

        if count == 0 do
          []
        else
          wire_charge(budget, count * 8)

          for i <- 0..(count - 1) do
            wire_read_i64(buf, wire_vector_elem_pos(abs, i, 8))
          end
        end
    end
  end

  defp sparse_tensor_index_coo__decode_field_indicesBuffer(buf, pos) do
    case wire_read_vtable_field(buf, pos, 8) do
      0 -> nil
      o -> buffer__decode_at(buf, pos + o)
    end
  end

  defp sparse_tensor_index_coo__decode_field_isCanonical(buf, pos) do
    case wire_read_vtable_field(buf, pos, 10) do
      0 -> false
      o -> wire_read_bool(buf, pos + o)
    end
  end

  @type sparse_tensor_index_csf_t :: %{
          indptrType: int_t() | nil,
          indptrBuffers: [buffer_t() | nil],
          indicesType: int_t() | nil,
          indicesBuffers: [buffer_t() | nil],
          axisOrder: [integer() | nil]
        }

  defp sparse_tensor_index_csf__decode_at(buf, pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{
      indptrType: sparse_tensor_index_csf__decode_field_indptrType(buf, pos, depth - 1, budget),
      indptrBuffers:
        sparse_tensor_index_csf__decode_field_indptrBuffers(buf, pos, depth - 1, budget),
      indicesType: sparse_tensor_index_csf__decode_field_indicesType(buf, pos, depth - 1, budget),
      indicesBuffers:
        sparse_tensor_index_csf__decode_field_indicesBuffers(buf, pos, depth - 1, budget),
      axisOrder: sparse_tensor_index_csf__decode_field_axisOrder(buf, pos, depth - 1, budget)
    }
  end

  defp sparse_tensor_index_csf__build(builder, value) when is_map(value) do
    Enum.each([:indptrType, :indptrBuffers, :indicesType, :indicesBuffers, :axisOrder], fn name ->
      case Map.get(value, name) do
        nil -> throw({:flatbuf_required, name})
        _ -> :ok
      end
    end)

    b = builder

    {b, addr_indptrType} =
      case Map.get(value, :indptrType) do
        nil -> {b, nil}
        v -> int__build(b, v)
      end

    {b, addr_indptrBuffers} =
      case Map.get(value, :indptrBuffers) do
        nil ->
          {b, nil}

        list when is_list(list) ->
          count = length(list)
          b1 = wire_start_vector(b, count, 16, 8)

          b2 =
            list
            |> Enum.reverse()
            |> Enum.reduce(b1, fn item, acc ->
              acc = wire_align(acc, 8)
              bin = buffer__encode(item)
              %{acc | bytes: [bin | acc.bytes], size: acc.size + byte_size(bin)}
            end)

          wire_end_vector(b2, count)
      end

    {b, addr_indicesType} =
      case Map.get(value, :indicesType) do
        nil -> {b, nil}
        v -> int__build(b, v)
      end

    {b, addr_indicesBuffers} =
      case Map.get(value, :indicesBuffers) do
        nil ->
          {b, nil}

        list when is_list(list) ->
          count = length(list)
          b1 = wire_start_vector(b, count, 16, 8)

          b2 =
            list
            |> Enum.reverse()
            |> Enum.reduce(b1, fn item, acc ->
              acc = wire_align(acc, 8)
              bin = buffer__encode(item)
              %{acc | bytes: [bin | acc.bytes], size: acc.size + byte_size(bin)}
            end)

          wire_end_vector(b2, count)
      end

    {b, addr_axisOrder} =
      case Map.get(value, :axisOrder) do
        nil ->
          {b, nil}

        list when is_list(list) ->
          list = Enum.map(list, &wire_check_scalar!(&1, :i32, :axisOrder))
          wire_create_scalar_vector(b, list, 4, 4, &wire_push_i32/2)
      end

    b = wire_start_table(b)
    b = wire_add_field_offset(b, 12, addr_axisOrder)
    b = wire_add_field_offset(b, 10, addr_indicesBuffers)
    b = wire_add_field_offset(b, 8, addr_indicesType)
    b = wire_add_field_offset(b, 6, addr_indptrBuffers)
    b = wire_add_field_offset(b, 4, addr_indptrType)
    wire_end_table(b)
  end

  defp sparse_tensor_index_csf__decode_field_indptrType(buf, pos, depth, budget) do
    case wire_read_vtable_field(buf, pos, 4) do
      0 -> nil
      o -> int__decode_at(buf, wire_follow_uoffset(buf, pos + o), depth, budget)
    end
  end

  defp sparse_tensor_index_csf__decode_field_indptrBuffers(buf, pos, _depth, budget) do
    case wire_read_vtable_field(buf, pos, 6) do
      0 ->
        []

      o ->
        abs = wire_follow_uoffset(buf, pos + o)
        count = wire_read_vector_count(buf, abs)

        if count == 0 do
          []
        else
          wire_charge(budget, count * 16)

          for i <- 0..(count - 1) do
            buffer__decode_at(buf, wire_vector_elem_pos(abs, i, 16))
          end
        end
    end
  end

  defp sparse_tensor_index_csf__decode_field_indicesType(buf, pos, depth, budget) do
    case wire_read_vtable_field(buf, pos, 8) do
      0 -> nil
      o -> int__decode_at(buf, wire_follow_uoffset(buf, pos + o), depth, budget)
    end
  end

  defp sparse_tensor_index_csf__decode_field_indicesBuffers(buf, pos, _depth, budget) do
    case wire_read_vtable_field(buf, pos, 10) do
      0 ->
        []

      o ->
        abs = wire_follow_uoffset(buf, pos + o)
        count = wire_read_vector_count(buf, abs)

        if count == 0 do
          []
        else
          wire_charge(budget, count * 16)

          for i <- 0..(count - 1) do
            buffer__decode_at(buf, wire_vector_elem_pos(abs, i, 16))
          end
        end
    end
  end

  defp sparse_tensor_index_csf__decode_field_axisOrder(buf, pos, _depth, budget) do
    case wire_read_vtable_field(buf, pos, 12) do
      0 ->
        []

      o ->
        abs = wire_follow_uoffset(buf, pos + o)
        count = wire_read_vector_count(buf, abs)

        if count == 0 do
          []
        else
          wire_charge(budget, count * 4)

          for i <- 0..(count - 1) do
            wire_read_i32(buf, wire_vector_elem_pos(abs, i, 4))
          end
        end
    end
  end

  @type struct__t :: %{}

  defp struct___decode_at(_buf, _pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{}
  end

  defp struct___build(builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)
    wire_end_table(b)
  end

  @type tensor_t :: %{
          type: type_t(),
          shape: [tensor_dim_t() | nil],
          strides: [integer() | nil],
          data: buffer_t() | nil
        }

  defp tensor__decode_at(buf, pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{
      type: tensor__decode_field_type(buf, pos, depth - 1, budget),
      shape: tensor__decode_field_shape(buf, pos, depth - 1, budget),
      strides: tensor__decode_field_strides(buf, pos, depth - 1, budget),
      data: tensor__decode_field_data(buf, pos)
    }
  end

  defp tensor__build(builder, value) when is_map(value) do
    Enum.each([:type, :shape, :data], fn name ->
      case Map.get(value, name) do
        nil -> throw({:flatbuf_required, name})
        _ -> :ok
      end
    end)

    b = builder

    {b, disc_type, addr_type} =
      case Map.get(value, :type) do
        nil ->
          {b, 0, nil}

        {variant_atom, variant_value} ->
          {b2, addr} = type__build_variant(b, variant_atom, variant_value)
          {b2, type__discriminator(variant_atom), addr}
      end

    {b, addr_shape} =
      case Map.get(value, :shape) do
        nil ->
          {b, nil}

        list when is_list(list) ->
          list = list

          {addrs, b} =
            Enum.map_reduce(list, b, fn item, acc ->
              {acc2, a} = tensor_dim__build(acc, item)
              {a, acc2}
            end)

          wire_create_offset_vector(b, addrs)
      end

    {b, addr_strides} =
      case Map.get(value, :strides) do
        nil ->
          {b, nil}

        list when is_list(list) ->
          list = Enum.map(list, &wire_check_scalar!(&1, :i64, :strides))
          wire_create_scalar_vector(b, list, 8, 8, &wire_push_i64/2)
      end

    b = wire_start_table(b)

    b =
      case Map.get(value, :data) do
        nil -> b
        v -> wire_add_field_struct(b, 12, buffer__encode(v), 8)
      end

    b = wire_add_field_offset(b, 10, addr_strides)
    b = wire_add_field_offset(b, 8, addr_shape)
    b = wire_add_field_offset(b, 6, addr_type)
    b = wire_add_field_scalar(b, 4, disc_type, 0, &wire_push_u8/2)
    wire_end_table(b)
  end

  defp tensor__decode_field_type(buf, pos, depth, budget) do
    case wire_read_vtable_field(buf, pos, 4) do
      0 ->
        nil

      type_o ->
        case wire_read_vtable_field(buf, pos, 6) do
          0 ->
            nil

          value_o ->
            disc = wire_read_u8(buf, pos + type_o)
            abs_pos = wire_follow_uoffset(buf, pos + value_o)
            type__decode_variant(buf, disc, abs_pos, depth, budget)
        end
    end
  end

  defp tensor__decode_field_shape(buf, pos, depth, budget) do
    case wire_read_vtable_field(buf, pos, 8) do
      0 ->
        []

      o ->
        abs = wire_follow_uoffset(buf, pos + o)
        count = wire_read_vector_count(buf, abs)

        if count == 0 do
          []
        else
          wire_charge(budget, count * 4)

          for i <- 0..(count - 1) do
            tensor_dim__decode_at(
              buf,
              wire_follow_uoffset(buf, wire_vector_elem_pos(abs, i, 4)),
              depth,
              budget
            )
          end
        end
    end
  end

  defp tensor__decode_field_strides(buf, pos, _depth, budget) do
    case wire_read_vtable_field(buf, pos, 10) do
      0 ->
        []

      o ->
        abs = wire_follow_uoffset(buf, pos + o)
        count = wire_read_vector_count(buf, abs)

        if count == 0 do
          []
        else
          wire_charge(budget, count * 8)

          for i <- 0..(count - 1) do
            wire_read_i64(buf, wire_vector_elem_pos(abs, i, 8))
          end
        end
    end
  end

  defp tensor__decode_field_data(buf, pos) do
    case wire_read_vtable_field(buf, pos, 12) do
      0 -> nil
      o -> buffer__decode_at(buf, pos + o)
    end
  end

  @type tensor_dim_t :: %{size: integer() | nil, name: String.t() | nil}

  defp tensor_dim__decode_at(buf, pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{
      size: tensor_dim__decode_field_size(buf, pos),
      name: tensor_dim__decode_field_name(buf, pos)
    }
  end

  defp tensor_dim__build(builder, value) when is_map(value) do
    b = builder

    {b, addr_name} =
      case Map.get(value, :name) do
        nil -> {b, nil}
        s when is_binary(s) -> wire_create_string(b, s)
      end

    b = wire_start_table(b)
    b = wire_add_field_offset(b, 6, addr_name)

    b =
      wire_add_field_scalar(
        b,
        4,
        wire_check_scalar!(Map.get(value, :size, 0), :i64, :size),
        0,
        &wire_push_i64/2
      )

    wire_end_table(b)
  end

  defp tensor_dim__decode_field_size(buf, pos) do
    case wire_read_vtable_field(buf, pos, 4) do
      0 -> 0
      o -> wire_read_i64(buf, pos + o)
    end
  end

  defp tensor_dim__decode_field_name(buf, pos) do
    case wire_read_vtable_field(buf, pos, 6) do
      0 -> nil
      o -> wire_read_string_at(buf, wire_follow_uoffset(buf, pos + o))
    end
  end

  @type time_t :: %{unit: time_unit_t() | nil, bitWidth: integer() | nil}

  defp time__decode_at(buf, pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{
      unit: time__decode_field_unit(buf, pos),
      bitWidth: time__decode_field_bitWidth(buf, pos)
    }
  end

  defp time__build(builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)

    b =
      wire_add_field_scalar(
        b,
        6,
        wire_check_scalar!(Map.get(value, :bitWidth, 32), :i32, :bitWidth),
        32,
        &wire_push_i32/2
      )

    b =
      case Map.get(value, :unit, :MILLISECOND) do
        nil ->
          throw({:invalid_scalar, :unit, :i16, nil})

        v ->
          wire_add_field_scalar(
            b,
            4,
            wire_check_scalar!(time_unit_value(v), :i16, :unit),
            1,
            &wire_push_i16/2
          )
      end

    wire_end_table(b)
  end

  defp time__decode_field_unit(buf, pos) do
    case wire_read_vtable_field(buf, pos, 4) do
      0 -> :MILLISECOND
      o -> time_unit_from_value(wire_read_i16(buf, pos + o))
    end
  end

  defp time__decode_field_bitWidth(buf, pos) do
    case wire_read_vtable_field(buf, pos, 6) do
      0 -> 32
      o -> wire_read_i32(buf, pos + o)
    end
  end

  @type timestamp_t :: %{unit: time_unit_t() | nil, timezone: String.t() | nil}

  defp timestamp__decode_at(buf, pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{
      unit: timestamp__decode_field_unit(buf, pos),
      timezone: timestamp__decode_field_timezone(buf, pos)
    }
  end

  defp timestamp__build(builder, value) when is_map(value) do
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
        nil ->
          throw({:invalid_scalar, :unit, :i16, nil})

        v ->
          wire_add_field_scalar(
            b,
            4,
            wire_check_scalar!(time_unit_value(v), :i16, :unit),
            0,
            &wire_push_i16/2
          )
      end

    wire_end_table(b)
  end

  defp timestamp__decode_field_unit(buf, pos) do
    case wire_read_vtable_field(buf, pos, 4) do
      0 -> :SECOND
      o -> time_unit_from_value(wire_read_i16(buf, pos + o))
    end
  end

  defp timestamp__decode_field_timezone(buf, pos) do
    case wire_read_vtable_field(buf, pos, 6) do
      0 -> nil
      o -> wire_read_string_at(buf, wire_follow_uoffset(buf, pos + o))
    end
  end

  @type union_t :: %{mode: union_mode_t() | nil, typeIds: [integer() | nil]}

  defp union__decode_at(buf, pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{
      mode: union__decode_field_mode(buf, pos),
      typeIds: union__decode_field_typeIds(buf, pos, depth - 1, budget)
    }
  end

  defp union__build(builder, value) when is_map(value) do
    b = builder

    {b, addr_typeIds} =
      case Map.get(value, :typeIds) do
        nil ->
          {b, nil}

        list when is_list(list) ->
          list = Enum.map(list, &wire_check_scalar!(&1, :i32, :typeIds))
          wire_create_scalar_vector(b, list, 4, 4, &wire_push_i32/2)
      end

    b = wire_start_table(b)
    b = wire_add_field_offset(b, 6, addr_typeIds)

    b =
      case Map.get(value, :mode, :Sparse) do
        nil ->
          throw({:invalid_scalar, :mode, :i16, nil})

        v ->
          wire_add_field_scalar(
            b,
            4,
            wire_check_scalar!(union_mode_value(v), :i16, :mode),
            0,
            &wire_push_i16/2
          )
      end

    wire_end_table(b)
  end

  defp union__decode_field_mode(buf, pos) do
    case wire_read_vtable_field(buf, pos, 4) do
      0 -> :Sparse
      o -> union_mode_from_value(wire_read_i16(buf, pos + o))
    end
  end

  defp union__decode_field_typeIds(buf, pos, _depth, budget) do
    case wire_read_vtable_field(buf, pos, 6) do
      0 ->
        []

      o ->
        abs = wire_follow_uoffset(buf, pos + o)
        count = wire_read_vector_count(buf, abs)

        if count == 0 do
          []
        else
          wire_charge(budget, count * 4)

          for i <- 0..(count - 1) do
            wire_read_i32(buf, wire_vector_elem_pos(abs, i, 4))
          end
        end
    end
  end

  @type utf8_t :: %{}

  defp utf8__decode_at(_buf, _pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{}
  end

  defp utf8__build(builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)
    wire_end_table(b)
  end

  @type utf8_view_t :: %{}

  defp utf8_view__decode_at(_buf, _pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{}
  end

  defp utf8_view__build(builder, value) when is_map(value) do
    b = builder
    b = wire_start_table(b)
    wire_end_table(b)
  end

  @type block_t :: %{offset: integer(), metaDataLength: integer(), bodyLength: integer()}

  @spec block__decode_at(binary(), non_neg_integer()) :: block_t()
  defp block__decode_at(buf, pos) do
    %{
      offset: wire_read_i64(buf, pos + 0),
      metaDataLength: wire_read_i32(buf, pos + 8),
      bodyLength: wire_read_i64(buf, pos + 16)
    }
  end

  @spec block__encode(block_t() | map()) :: binary()
  defp block__encode(value) do
    _ = value

    <<wire_check_scalar!(Map.get(value, :offset, 0), :i64, :offset)::little-signed-64,
      wire_check_scalar!(Map.get(value, :metaDataLength, 0), :i32, :metaDataLength)::little-signed-32,
      0::size(32),
      wire_check_scalar!(Map.get(value, :bodyLength, 0), :i64, :bodyLength)::little-signed-64>>
  end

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
    {depth, budget} = wire_limits(buf, opts)

    try do
      {:ok, footer__decode_at(buf, wire_root_table_pos(buf), depth, budget)}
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
    end
  end

  defp footer__decode_at(buf, pos, depth, budget) do
    wire_charge_table(depth, budget)

    %{
      version: footer__decode_field_version(buf, pos),
      schema: footer__decode_field_schema(buf, pos, depth - 1, budget),
      dictionaries: footer__decode_field_dictionaries(buf, pos, depth - 1, budget),
      recordBatches: footer__decode_field_recordBatches(buf, pos, depth - 1, budget),
      custom_metadata: footer__decode_field_custom_metadata(buf, pos, depth - 1, budget)
    }
  end

  @doc "Build this table inside an existing builder. Returns `{builder, addr}`."
  def build_footer(builder, value) when is_map(value) do
    b = builder

    {b, addr_schema} =
      case Map.get(value, :schema) do
        nil -> {b, nil}
        v -> schema__build(b, v)
      end

    {b, addr_dictionaries} =
      case Map.get(value, :dictionaries) do
        nil ->
          {b, nil}

        list when is_list(list) ->
          count = length(list)
          b1 = wire_start_vector(b, count, 24, 8)

          b2 =
            list
            |> Enum.reverse()
            |> Enum.reduce(b1, fn item, acc ->
              acc = wire_align(acc, 8)
              bin = block__encode(item)
              %{acc | bytes: [bin | acc.bytes], size: acc.size + byte_size(bin)}
            end)

          wire_end_vector(b2, count)
      end

    {b, addr_recordBatches} =
      case Map.get(value, :recordBatches) do
        nil ->
          {b, nil}

        list when is_list(list) ->
          count = length(list)
          b1 = wire_start_vector(b, count, 24, 8)

          b2 =
            list
            |> Enum.reverse()
            |> Enum.reduce(b1, fn item, acc ->
              acc = wire_align(acc, 8)
              bin = block__encode(item)
              %{acc | bytes: [bin | acc.bytes], size: acc.size + byte_size(bin)}
            end)

          wire_end_vector(b2, count)
      end

    {b, addr_custom_metadata} =
      case Map.get(value, :custom_metadata) do
        nil ->
          {b, nil}

        list when is_list(list) ->
          list = list

          {addrs, b} =
            Enum.map_reduce(list, b, fn item, acc ->
              {acc2, a} = key_value__build(acc, item)
              {a, acc2}
            end)

          wire_create_offset_vector(b, addrs)
      end

    b = wire_start_table(b)
    b = wire_add_field_offset(b, 12, addr_custom_metadata)
    b = wire_add_field_offset(b, 10, addr_recordBatches)
    b = wire_add_field_offset(b, 8, addr_dictionaries)
    b = wire_add_field_offset(b, 6, addr_schema)

    b =
      case Map.get(value, :version, :V1) do
        nil ->
          throw({:invalid_scalar, :version, :i16, nil})

        v ->
          wire_add_field_scalar(
            b,
            4,
            wire_check_scalar!(metadata_version_value(v), :i16, :version),
            0,
            &wire_push_i16/2
          )
      end

    wire_end_table(b)
  end

  defp footer__decode_field_version(buf, pos) do
    case wire_read_vtable_field(buf, pos, 4) do
      0 -> :V1
      o -> metadata_version_from_value(wire_read_i16(buf, pos + o))
    end
  end

  defp footer__decode_field_schema(buf, pos, depth, budget) do
    case wire_read_vtable_field(buf, pos, 6) do
      0 -> nil
      o -> schema__decode_at(buf, wire_follow_uoffset(buf, pos + o), depth, budget)
    end
  end

  defp footer__decode_field_dictionaries(buf, pos, _depth, budget) do
    case wire_read_vtable_field(buf, pos, 8) do
      0 ->
        []

      o ->
        abs = wire_follow_uoffset(buf, pos + o)
        count = wire_read_vector_count(buf, abs)

        if count == 0 do
          []
        else
          wire_charge(budget, count * 24)

          for i <- 0..(count - 1) do
            block__decode_at(buf, wire_vector_elem_pos(abs, i, 24))
          end
        end
    end
  end

  defp footer__decode_field_recordBatches(buf, pos, _depth, budget) do
    case wire_read_vtable_field(buf, pos, 10) do
      0 ->
        []

      o ->
        abs = wire_follow_uoffset(buf, pos + o)
        count = wire_read_vector_count(buf, abs)

        if count == 0 do
          []
        else
          wire_charge(budget, count * 24)

          for i <- 0..(count - 1) do
            block__decode_at(buf, wire_vector_elem_pos(abs, i, 24))
          end
        end
    end
  end

  defp footer__decode_field_custom_metadata(buf, pos, depth, budget) do
    case wire_read_vtable_field(buf, pos, 12) do
      0 ->
        []

      o ->
        abs = wire_follow_uoffset(buf, pos + o)
        count = wire_read_vector_count(buf, abs)

        if count == 0 do
          []
        else
          wire_charge(budget, count * 4)

          for i <- 0..(count - 1) do
            key_value__decode_at(
              buf,
              wire_follow_uoffset(buf, wire_vector_elem_pos(abs, i, 4)),
              depth,
              budget
            )
          end
        end
    end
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

  defp wire_read_u8(buf, off), do: :binary.at(buf, off)

  defp wire_read_i8(buf, off) do
    <<v::signed-8>> = binary_part(buf, off, 1)
    v
  end

  defp wire_read_u16(buf, off) do
    <<v::little-16>> = binary_part(buf, off, 2)
    v
  end

  defp wire_read_i16(buf, off) do
    <<v::little-signed-16>> = binary_part(buf, off, 2)
    v
  end

  defp wire_read_u32(buf, off) do
    <<v::little-32>> = binary_part(buf, off, 4)
    v
  end

  defp wire_read_i32(buf, off) do
    <<v::little-signed-32>> = binary_part(buf, off, 4)
    v
  end

  defp wire_read_i64(buf, off) do
    <<v::little-signed-64>> = binary_part(buf, off, 8)
    v
  end

  defp wire_read_bool(buf, off), do: wire_read_u8(buf, off) != 0

  defp wire_follow_uoffset(buf, off), do: off + wire_read_u32(buf, off)

  defp wire_root_table_pos(buf), do: wire_follow_uoffset(buf, 0)

  defp wire_read_vtable_field(buf, table_pos, slot) do
    soffset = wire_read_i32(buf, table_pos)
    vt_pos = table_pos - soffset
    vt_size = wire_read_u16(buf, vt_pos)

    if slot >= vt_size do
      0
    else
      wire_read_u16(buf, vt_pos + slot)
    end
  end

  defp wire_read_string_at(buf, pos) do
    len = wire_read_u32(buf, pos)
    binary_part(buf, pos + 4, len)
  end

  defp wire_read_vector_count(buf, pos), do: wire_read_u32(buf, pos)

  defp wire_vector_elem_pos(pos, i, elem_size), do: pos + 4 + i * elem_size

  defp wire_limits(buf, opts) do
    max_depth =
      case Keyword.get(opts, :max_depth, 64) do
        n when is_integer(n) and n >= 0 ->
          n

        other ->
          raise ArgumentError,
                ":max_depth must be a non-negative integer, got: " <> inspect(other)
      end

    initial =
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

    budget = :atomics.new(1, signed: true)
    :atomics.put(budget, 1, initial)
    {max_depth, budget}
  end

  defp wire_charge_table(depth, budget) do
    if depth <= 0, do: throw({:flatbuf_limit, :depth_exceeded})
    wire_charge(budget, 4)
  end

  defp wire_charge(budget, n) do
    if :atomics.sub_get(budget, 1, n) < 0 do
      throw({:flatbuf_limit, :budget_exceeded})
    end

    :ok
  end

  defp wire_check_scalar!(value, kind, field) do
    cond do
      kind == :bool ->
        if is_boolean(value), do: value, else: throw({:invalid_scalar, field, :bool, value})

      kind == :f32 or kind == :f64 ->
        if is_number(value) or value in [:nan, :infinity, :neg_infinity],
          do: value,
          else: throw({:invalid_scalar, field, kind, value})

      true ->
        {lo, hi} = wire_scalar_range(kind)

        cond do
          not is_integer(value) -> throw({:invalid_scalar, field, kind, value})
          value < lo or value > hi -> throw({:scalar_out_of_range, field, kind, value})
          true -> value
        end
    end
  end

  defp wire_scalar_range(:i8), do: {-0x80, 0x7F}
  defp wire_scalar_range(:u8), do: {0, 0xFF}
  defp wire_scalar_range(:i16), do: {-0x8000, 0x7FFF}
  defp wire_scalar_range(:u16), do: {0, 0xFFFF}
  defp wire_scalar_range(:i32), do: {-0x80000000, 0x7FFFFFFF}
  defp wire_scalar_range(:u32), do: {0, 0xFFFFFFFF}
  defp wire_scalar_range(:i64), do: {-0x8000000000000000, 0x7FFFFFFFFFFFFFFF}
  defp wire_scalar_range(:u64), do: {0, 0xFFFFFFFFFFFFFFFF}

  defp wire_new_builder,
    do: %{bytes: [], size: 0, minalign: 1, current_object: nil, string_cache: %{}, vtables: %{}}

  defp wire_to_binary(%{bytes: bytes}), do: IO.iodata_to_binary(bytes)

  defp wire_push_raw(b, bin) when is_binary(bin) do
    case byte_size(bin) do
      0 -> b
      n -> %{b | bytes: [bin | b.bytes], size: b.size + n}
    end
  end

  defp wire_pad_to(pos, n) do
    r = rem(pos, n)
    if r == 0, do: 0, else: n - r
  end

  defp wire_align(b, n) do
    pad = wire_pad_to(b.size, n)

    b
    |> Map.update!(:minalign, &max(&1, n))
    |> wire_push_raw(:binary.copy(<<0>>, pad))
  end

  defp wire_pre_align(b, len, n) do
    pad = wire_pad_to(b.size + len, n)

    b
    |> Map.update!(:minalign, &max(&1, n))
    |> wire_push_raw(:binary.copy(<<0>>, pad))
  end

  defp wire_push_u8(b, v), do: b |> wire_align(1) |> wire_push_raw(<<v::8>>)

  defp wire_push_i8(b, v), do: b |> wire_align(1) |> wire_push_raw(<<v::signed-8>>)

  defp wire_push_i16(b, v), do: b |> wire_align(2) |> wire_push_raw(<<v::little-signed-16>>)

  defp wire_push_i32(b, v), do: b |> wire_align(4) |> wire_push_raw(<<v::little-signed-32>>)

  defp wire_push_i64(b, v), do: b |> wire_align(8) |> wire_push_raw(<<v::little-signed-64>>)

  defp wire_push_bool(b, v), do: wire_push_u8(b, if(v, do: 1, else: 0))

  defp wire_create_string(b, str) when is_binary(str) do
    len = byte_size(str)
    b = wire_pre_align(b, len + 1, 4)
    b = wire_push_raw(b, <<0>>)
    b = wire_push_raw(b, str)
    b = b |> Map.update!(:minalign, &max(&1, 4)) |> wire_push_raw(<<len::little-32>>)
    {b, b.size}
  end

  defp wire_start_vector(b, count, elem_size, elem_align) do
    total = count * elem_size

    b
    |> wire_pre_align(total, 4)
    |> wire_pre_align(total, elem_align)
  end

  defp wire_end_vector(b, count) do
    b =
      b
      |> Map.update!(:minalign, &max(&1, 4))
      |> wire_push_raw(<<count::little-32>>)

    {b, b.size}
  end

  defp wire_create_scalar_vector(b, values, elem_size, elem_align, push_fn) do
    count = length(values)
    b = wire_start_vector(b, count, elem_size, elem_align)

    b =
      values
      |> Enum.reverse()
      |> Enum.reduce(b, fn v, acc -> push_fn.(acc, v) end)

    wire_end_vector(b, count)
  end

  defp wire_create_offset_vector(b, addrs) do
    count = length(addrs)
    b = wire_start_vector(b, count, 4, 4)

    b =
      addrs
      |> Enum.reverse()
      |> Enum.reduce(b, fn addr, acc ->
        acc = wire_align(acc, 4)
        uoff = if addr == nil, do: 0, else: acc.size + 4 - addr
        wire_push_raw(acc, <<uoff::little-32>>)
      end)

    wire_end_vector(b, count)
  end

  defp wire_start_table(b) do
    if b.current_object != nil, do: raise(ArgumentError, "table already in progress")
    b = wire_align(b, 4)
    %{b | current_object: %{start_size: b.size, slots: []}}
  end

  defp wire_slot(b, slot_num, field_addr) do
    obj = b.current_object
    %{b | current_object: %{obj | slots: [{slot_num, field_addr} | obj.slots]}}
  end

  defp wire_add_field_scalar(b, slot_num, value, default, push_fn) do
    if value == default do
      b
    else
      b = push_fn.(b, value)
      wire_slot(b, slot_num, b.size)
    end
  end

  defp wire_add_field_offset(b, slot_num, target_addr) do
    case target_addr do
      nil ->
        b

      addr ->
        b = wire_align(b, 4)
        uoff = b.size + 4 - addr
        b = wire_push_raw(b, <<uoff::little-32>>)
        wire_slot(b, slot_num, b.size)
    end
  end

  defp wire_add_field_struct(b, slot_num, bin, struct_align) do
    b = wire_align(b, struct_align)
    b = wire_push_raw(b, bin)
    wire_slot(b, slot_num, b.size)
  end

  defp wire_end_table(b) do
    obj = b.current_object
    slots = obj.slots
    start_size = obj.start_size

    max_slot =
      case slots do
        [] -> 0
        _ -> slots |> Enum.map(&elem(&1, 0)) |> Enum.max()
      end

    num_field_slots =
      cond do
        max_slot < 4 -> 0
        true -> div(max_slot - 4, 2) + 1
      end

    max_voffset = 4 + num_field_slots * 2

    b = wire_align(b, 4)
    s_addr = b.size + 4
    table_object_size = s_addr - start_size

    locs_by_slot = Map.new(slots)

    entries =
      if num_field_slots == 0 do
        []
      else
        for i <- 0..(num_field_slots - 1) do
          slot_num = 4 + i * 2

          case Map.fetch(locs_by_slot, slot_num) do
            {:ok, f_addr} -> <<s_addr - f_addr::little-16>>
            :error -> <<0::little-16>>
          end
        end
      end

    vt_bin =
      IO.iodata_to_binary([
        <<max_voffset::little-16>>,
        <<table_object_size::little-16>>,
        entries
      ])

    case Map.fetch(b.vtables, vt_bin) do
      {:ok, existing_v_addr} ->
        soffset_value = existing_v_addr - s_addr
        b = wire_push_raw(b, <<soffset_value::little-signed-32>>)
        {%{b | current_object: nil}, s_addr}

      :error ->
        v_addr = s_addr + max_voffset
        soffset_value = v_addr - s_addr

        b = wire_push_raw(b, <<soffset_value::little-signed-32>>)

        b =
          b
          |> Map.update!(:minalign, &max(&1, 2))
          |> wire_push_raw(vt_bin)

        {%{b | current_object: nil, vtables: Map.put(b.vtables, vt_bin, v_addr)}, s_addr}
    end
  end

  defp wire_finish(b, root_addr, opts) do
    file_id = Keyword.get(opts, :file_identifier)
    size_prefix? = Keyword.get(opts, :size_prefix, false)

    total =
      4 +
        if(file_id, do: 4, else: 0) +
        if(size_prefix?, do: 4, else: 0)

    b = wire_pre_align(b, total, b.minalign)

    b =
      if file_id do
        wire_push_raw(b, file_id)
      else
        b
      end

    uoff = b.size + 4 - root_addr
    b = wire_push_raw(b, <<uoff::little-32>>)

    b =
      if size_prefix? do
        wire_push_raw(b, <<b.size::little-32>>)
      else
        b
      end

    b
  end
end
