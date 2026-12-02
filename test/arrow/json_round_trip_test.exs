# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.JsonRoundTripTest do
  use ExUnit.Case, async: true

  alias Arrow.Json

  defp round_trip(json) do
    {:ok, %{schema: schema, batches: batches}} = Json.decode(json)
    encoded = Json.encode(schema, batches)
    {:ok, redecoded} = Json.decode(IO.iodata_to_binary(encoded))
    assert redecoded.schema == schema
    assert redecoded.batches == batches
    {schema, batches}
  end

  test "Null column" do
    json = %{
      "schema" => %{
        "fields" => [
          %{"name" => "n", "type" => %{"name" => "null"}, "nullable" => true, "children" => []}
        ]
      },
      "batches" => [%{"count" => 4, "columns" => [%{"name" => "n", "count" => 4}]}]
    }

    {%{fields: [field]}, [%{columns: [col]}]} = round_trip(json)
    assert field.type == Arrow.Type.null()
    assert %{type: %{name: :null}, length: 4} = col
  end

  test "Bool column with nulls" do
    json = %{
      "schema" => %{
        "fields" => [
          %{"name" => "b", "type" => %{"name" => "bool"}, "nullable" => true, "children" => []}
        ]
      },
      "batches" => [
        %{
          "count" => 4,
          "columns" => [
            %{
              "name" => "b",
              "count" => 4,
              "VALIDITY" => [1, 0, 1, 1],
              "DATA" => [1, 0, 0, 1]
            }
          ]
        }
      ]
    }

    {_schema, [%{columns: [col]}]} = round_trip(json)
    assert col.null_count == 1
    assert Arrow.Buffer.unpack_bool_values(col.values, 4) == [1, 0, 0, 1]
  end

  test "Int32 column" do
    json = %{
      "schema" => %{
        "fields" => [
          %{
            "name" => "i",
            "type" => %{"name" => "int", "bitWidth" => 32, "isSigned" => true},
            "nullable" => true,
            "children" => []
          }
        ]
      },
      "batches" => [
        %{
          "count" => 5,
          "columns" => [
            %{
              "name" => "i",
              "count" => 5,
              "VALIDITY" => [1, 1, 0, 1, 1],
              "DATA" => [-2_147_483_648, -1, 0, 1, 2_147_483_647]
            }
          ]
        }
      ]
    }

    {_schema, [%{columns: [%{type: %{name: :int, bit_width: 32, signed: true}} = col]}]} =
      round_trip(json)

    assert col.null_count == 1

    assert Arrow.Buffer.unpack_primitive(col.values, :int32, 5) ==
             [-2_147_483_648, -1, 0, 1, 2_147_483_647]
  end

  test "Int64 column uses string DATA" do
    json = %{
      "schema" => %{
        "fields" => [
          %{
            "name" => "i",
            "type" => %{"name" => "int", "bitWidth" => 64, "isSigned" => true},
            "nullable" => true,
            "children" => []
          }
        ]
      },
      "batches" => [
        %{
          "count" => 3,
          "columns" => [
            %{
              "name" => "i",
              "count" => 3,
              "VALIDITY" => [1, 1, 1],
              "DATA" => ["-9223372036854775808", "0", "9223372036854775807"]
            }
          ]
        }
      ]
    }

    {_schema, [%{columns: [%{type: %{name: :int, bit_width: 64, signed: true}}]}]} =
      round_trip(json)
  end

  test "UInt64 column" do
    json = %{
      "schema" => %{
        "fields" => [
          %{
            "name" => "u",
            "type" => %{"name" => "int", "bitWidth" => 64, "isSigned" => false},
            "nullable" => true,
            "children" => []
          }
        ]
      },
      "batches" => [
        %{
          "count" => 2,
          "columns" => [
            %{
              "name" => "u",
              "count" => 2,
              "VALIDITY" => [1, 1],
              "DATA" => ["0", "18446744073709551615"]
            }
          ]
        }
      ]
    }

    {_schema, [%{columns: [%{type: %{name: :int, bit_width: 64, signed: false}} = col]}]} =
      round_trip(json)

    assert Arrow.Buffer.unpack_primitive(col.values, :uint64, 2) ==
             [0, 18_446_744_073_709_551_615]
  end

  test "Float64 column" do
    json = %{
      "schema" => %{
        "fields" => [
          %{
            "name" => "f",
            "type" => %{"name" => "floatingpoint", "precision" => "DOUBLE"},
            "nullable" => true,
            "children" => []
          }
        ]
      },
      "batches" => [
        %{
          "count" => 3,
          "columns" => [
            %{
              "name" => "f",
              "count" => 3,
              "VALIDITY" => [1, 0, 1],
              "DATA" => [3.14, 0.0, -2.5]
            }
          ]
        }
      ]
    }

    {_schema, [%{columns: [%{type: %{name: :floating_point, precision: :double}}]}]} =
      round_trip(json)
  end

  test "Utf8 column" do
    json = %{
      "schema" => %{
        "fields" => [
          %{"name" => "s", "type" => %{"name" => "utf8"}, "nullable" => true, "children" => []}
        ]
      },
      "batches" => [
        %{
          "count" => 4,
          "columns" => [
            %{
              "name" => "s",
              "count" => 4,
              "VALIDITY" => [1, 0, 1, 1],
              "OFFSET" => [0, 3, 3, 5, 10],
              "DATA" => ["foo", "", "ar", "rowarr"]
            }
          ]
        }
      ]
    }

    # The reader rebuilds OFFSET from DATA byte sizes, so the offsets check
    # only verifies the writer round-trips its own state. Pass through encode
    # and decode again to confirm symmetry.
    {:ok, %{batches: [batch1]}} = Json.decode(json)
    encoded = Json.encode(Arrow.schema(batch1.schema.fields), [batch1])
    {:ok, redecoded} = Json.decode(IO.iodata_to_binary(encoded))
    assert redecoded.batches == [batch1]
  end

  test "Binary column with hex DATA" do
    json = %{
      "schema" => %{
        "fields" => [
          %{
            "name" => "b",
            "type" => %{"name" => "binary"},
            "nullable" => true,
            "children" => []
          }
        ]
      },
      "batches" => [
        %{
          "count" => 3,
          "columns" => [
            %{
              "name" => "b",
              "count" => 3,
              "VALIDITY" => [1, 1, 0],
              "OFFSET" => [0, 2, 5, 5],
              "DATA" => ["DEAD", "BEEFCA", ""]
            }
          ]
        }
      ]
    }

    {_schema, [%{columns: [%{type: %{name: :binary}} = col]}]} = round_trip(json)

    assert Arrow.Buffer.slice_variable(col.offsets, col.values, 3) ==
             [<<0xDE, 0xAD>>, <<0xBE, 0xEF, 0xCA>>, <<>>]
  end

  test "Date32 column" do
    json = %{
      "schema" => %{
        "fields" => [
          %{
            "name" => "d",
            "type" => %{"name" => "date", "unit" => "DAY"},
            "nullable" => true,
            "children" => []
          }
        ]
      },
      "batches" => [
        %{
          "count" => 3,
          "columns" => [
            %{"name" => "d", "count" => 3, "VALIDITY" => [1, 1, 1], "DATA" => [0, 1, 20_000]}
          ]
        }
      ]
    }

    {_schema, [%{columns: [%{type: %{name: :date, unit: :day}}]}]} = round_trip(json)
  end

  test "Timestamp[us, UTC] column" do
    json = %{
      "schema" => %{
        "fields" => [
          %{
            "name" => "ts",
            "type" => %{
              "name" => "timestamp",
              "unit" => "MICROSECOND",
              "timezone" => "UTC"
            },
            "nullable" => false,
            "children" => []
          }
        ]
      },
      "batches" => [
        %{
          "count" => 2,
          "columns" => [
            %{
              "name" => "ts",
              "count" => 2,
              "VALIDITY" => [1, 1],
              "DATA" => ["1700000000000000", "1800000000000000"]
            }
          ]
        }
      ]
    }

    {_schema, [%{columns: [%{type: %{name: :timestamp}} = col]}]} = round_trip(json)
    assert col.type.unit == :microsecond
    assert col.type.timezone == "UTC"
  end

  test "List<Int32> column" do
    json = %{
      "schema" => %{
        "fields" => [
          %{
            "name" => "l",
            "type" => %{"name" => "list"},
            "nullable" => true,
            "children" => [
              %{
                "name" => "item",
                "type" => %{"name" => "int", "bitWidth" => 32, "isSigned" => true},
                "nullable" => true,
                "children" => []
              }
            ]
          }
        ]
      },
      "batches" => [
        %{
          "count" => 3,
          "columns" => [
            %{
              "name" => "l",
              "count" => 3,
              "VALIDITY" => [1, 1, 1],
              "OFFSET" => [0, 2, 2, 5],
              "children" => [
                %{
                  "name" => "item",
                  "count" => 5,
                  "VALIDITY" => [1, 1, 1, 1, 1],
                  "DATA" => [10, 20, 30, 40, 50]
                }
              ]
            }
          ]
        }
      ]
    }

    {_schema, [%{columns: [%{type: %{name: :list}}]}]} = round_trip(json)
  end

  test "Struct<Int32, Utf8> column" do
    json = %{
      "schema" => %{
        "fields" => [
          %{
            "name" => "s",
            "type" => %{"name" => "struct"},
            "nullable" => true,
            "children" => [
              %{
                "name" => "a",
                "type" => %{"name" => "int", "bitWidth" => 32, "isSigned" => true},
                "nullable" => true,
                "children" => []
              },
              %{
                "name" => "b",
                "type" => %{"name" => "utf8"},
                "nullable" => true,
                "children" => []
              }
            ]
          }
        ]
      },
      "batches" => [
        %{
          "count" => 2,
          "columns" => [
            %{
              "name" => "s",
              "count" => 2,
              "VALIDITY" => [1, 1],
              "children" => [
                %{"name" => "a", "count" => 2, "VALIDITY" => [1, 1], "DATA" => [1, 2]},
                %{
                  "name" => "b",
                  "count" => 2,
                  "VALIDITY" => [1, 0],
                  "OFFSET" => [0, 3, 3],
                  "DATA" => ["foo", ""]
                }
              ]
            }
          ]
        }
      ]
    }

    {_schema, [%{columns: [%{type: %{name: :struct}, children: [_a, _b]}]}]} =
      round_trip(json)
  end

  test "Time32[s] column" do
    json = %{
      "schema" => %{
        "fields" => [
          %{
            "name" => "t",
            "type" => %{"name" => "time", "bitWidth" => 32, "unit" => "SECOND"},
            "nullable" => true,
            "children" => []
          }
        ]
      },
      "batches" => [
        %{
          "count" => 3,
          "columns" => [
            %{"name" => "t", "count" => 3, "VALIDITY" => [1, 1, 1], "DATA" => [0, 3600, 86_399]}
          ]
        }
      ]
    }

    {_schema, [%{columns: [%{type: %{name: :time, bit_width: 32, unit: :second}}]}]} =
      round_trip(json)
  end

  test "Time64[ns] column" do
    json = %{
      "schema" => %{
        "fields" => [
          %{
            "name" => "t",
            "type" => %{"name" => "time", "bitWidth" => 64, "unit" => "NANOSECOND"},
            "nullable" => true,
            "children" => []
          }
        ]
      },
      "batches" => [
        %{
          "count" => 2,
          "columns" => [
            %{
              "name" => "t",
              "count" => 2,
              "VALIDITY" => [1, 1],
              "DATA" => ["0", "86399999999999"]
            }
          ]
        }
      ]
    }

    {_schema, [%{columns: [%{type: %{name: :time, bit_width: 64, unit: :nanosecond}}]}]} =
      round_trip(json)
  end

  test "Duration[us] column" do
    json = %{
      "schema" => %{
        "fields" => [
          %{
            "name" => "d",
            "type" => %{"name" => "duration", "unit" => "MICROSECOND"},
            "nullable" => true,
            "children" => []
          }
        ]
      },
      "batches" => [
        %{
          "count" => 2,
          "columns" => [
            %{
              "name" => "d",
              "count" => 2,
              "VALIDITY" => [1, 1],
              "DATA" => ["0", "1000000"]
            }
          ]
        }
      ]
    }

    {_schema, [%{columns: [%{type: %{name: :duration, unit: :microsecond}}]}]} =
      round_trip(json)
  end

  test "FixedSizeBinary column" do
    json = %{
      "schema" => %{
        "fields" => [
          %{
            "name" => "f",
            "type" => %{"name" => "fixedsizebinary", "byteWidth" => 3},
            "nullable" => true,
            "children" => []
          }
        ]
      },
      "batches" => [
        %{
          "count" => 2,
          "columns" => [
            %{
              "name" => "f",
              "count" => 2,
              "VALIDITY" => [1, 1],
              "DATA" => ["DEADBE", "CAFEBA"]
            }
          ]
        }
      ]
    }

    {_schema, [%{columns: [%{type: %{name: :fixed_size_binary}} = col]}]} = round_trip(json)
    assert col.type.byte_width == 3
    assert byte_size(col.values) == 6
  end

  test "FixedSizeList<Int32, 2> column" do
    json = %{
      "schema" => %{
        "fields" => [
          %{
            "name" => "fl",
            "type" => %{"name" => "fixedsizelist", "listSize" => 2},
            "nullable" => true,
            "children" => [
              %{
                "name" => "item",
                "type" => %{"name" => "int", "bitWidth" => 32, "isSigned" => true},
                "nullable" => true,
                "children" => []
              }
            ]
          }
        ]
      },
      "batches" => [
        %{
          "count" => 2,
          "columns" => [
            %{
              "name" => "fl",
              "count" => 2,
              "VALIDITY" => [1, 1],
              "children" => [
                %{
                  "name" => "item",
                  "count" => 4,
                  "VALIDITY" => [1, 1, 1, 1],
                  "DATA" => [10, 20, 30, 40]
                }
              ]
            }
          ]
        }
      ]
    }

    {_schema, [%{columns: [%{type: %{name: :fixed_size_list}} = col]}]} = round_trip(json)
    assert col.type.list_size == 2
  end

  for bw <- [32, 64, 128, 256] do
    max_val = Bitwise.bsl(1, bw - 1) - 1

    test "Decimal#{bw} column" do
      json = %{
        "schema" => %{
          "fields" => [
            %{
              "name" => "d",
              "type" => %{
                "name" => "decimal",
                "bitWidth" => unquote(bw),
                "precision" => 5,
                "scale" => 2
              },
              "nullable" => true,
              "children" => []
            }
          ]
        },
        "batches" => [
          %{
            "count" => 3,
            "columns" => [
              %{
                "name" => "d",
                "count" => 3,
                "VALIDITY" => [1, 0, 1],
                "DATA" => ["12345", "0", unquote(Integer.to_string(max_val))]
              }
            ]
          }
        ]
      }

      {_schema, [%{columns: [col]}]} = round_trip(json)
      assert col.type == Arrow.Type.decimal(unquote(bw), 5, 2)
      assert byte_size(col.values) == 3 * div(unquote(bw), 8)
    end
  end

  test "LargeUtf8 column" do
    json = %{
      "schema" => %{
        "fields" => [
          %{
            "name" => "s",
            "type" => %{"name" => "largeutf8"},
            "nullable" => true,
            "children" => []
          }
        ]
      },
      "batches" => [
        %{
          "count" => 3,
          "columns" => [
            %{
              "name" => "s",
              "count" => 3,
              "VALIDITY" => [1, 0, 1],
              "OFFSET" => ["0", "3", "3", "6"],
              "DATA" => ["foo", "", "bar"]
            }
          ]
        }
      ]
    }

    {_schema, [%{columns: [%{type: %{name: :large_utf8}} = col]}]} = round_trip(json)
    # int64 offsets: 4 entries * 8 bytes
    assert byte_size(col.offsets) == 32
  end

  test "LargeBinary column" do
    json = %{
      "schema" => %{
        "fields" => [
          %{
            "name" => "b",
            "type" => %{"name" => "largebinary"},
            "nullable" => true,
            "children" => []
          }
        ]
      },
      "batches" => [
        %{
          "count" => 2,
          "columns" => [
            %{
              "name" => "b",
              "count" => 2,
              "VALIDITY" => [1, 1],
              "OFFSET" => ["0", "2", "5"],
              "DATA" => ["DEAD", "BEEFCA"]
            }
          ]
        }
      ]
    }

    {_schema, [%{columns: [%{type: %{name: :large_binary}}]}]} = round_trip(json)
  end

  test "LargeList<Int32>" do
    json = %{
      "schema" => %{
        "fields" => [
          %{
            "name" => "l",
            "type" => %{"name" => "largelist"},
            "nullable" => true,
            "children" => [
              %{
                "name" => "item",
                "type" => %{"name" => "int", "bitWidth" => 32, "isSigned" => true},
                "nullable" => true,
                "children" => []
              }
            ]
          }
        ]
      },
      "batches" => [
        %{
          "count" => 3,
          "columns" => [
            %{
              "name" => "l",
              "count" => 3,
              "VALIDITY" => [1, 1, 1],
              "OFFSET" => ["0", "2", "2", "5"],
              "children" => [
                %{
                  "name" => "item",
                  "count" => 5,
                  "VALIDITY" => [1, 1, 1, 1, 1],
                  "DATA" => [10, 20, 30, 40, 50]
                }
              ]
            }
          ]
        }
      ]
    }

    {_schema, [%{columns: [%{type: %{name: :large_list}}]}]} = round_trip(json)
  end

  test "Interval YEAR_MONTH" do
    json = %{
      "schema" => %{
        "fields" => [
          %{
            "name" => "i",
            "type" => %{"name" => "interval", "unit" => "YEAR_MONTH"},
            "nullable" => true,
            "children" => []
          }
        ]
      },
      "batches" => [
        %{
          "count" => 3,
          "columns" => [
            %{
              "name" => "i",
              "count" => 3,
              "VALIDITY" => [1, 0, 1],
              "DATA" => [12, 0, -36]
            }
          ]
        }
      ]
    }

    {_schema, [%{columns: [%{type: %{name: :interval, unit: :year_month}} = col]}]} =
      round_trip(json)

    assert col.null_count == 1
  end

  test "Interval DAY_TIME" do
    json = %{
      "schema" => %{
        "fields" => [
          %{
            "name" => "i",
            "type" => %{"name" => "interval", "unit" => "DAY_TIME"},
            "nullable" => true,
            "children" => []
          }
        ]
      },
      "batches" => [
        %{
          "count" => 2,
          "columns" => [
            %{
              "name" => "i",
              "count" => 2,
              "VALIDITY" => [1, 1],
              "DATA" => [
                %{"days" => 5, "milliseconds" => 500},
                %{"days" => -2, "milliseconds" => 0}
              ]
            }
          ]
        }
      ]
    }

    {_schema, [%{columns: [%{type: %{name: :interval, unit: :day_time}} = col]}]} =
      round_trip(json)

    assert byte_size(col.values) == 16
  end

  test "Interval MONTH_DAY_NANO" do
    json = %{
      "schema" => %{
        "fields" => [
          %{
            "name" => "i",
            "type" => %{"name" => "interval", "unit" => "MONTH_DAY_NANO"},
            "nullable" => true,
            "children" => []
          }
        ]
      },
      "batches" => [
        %{
          "count" => 2,
          "columns" => [
            %{
              "name" => "i",
              "count" => 2,
              "VALIDITY" => [1, 1],
              "DATA" => [
                %{"months" => 1, "days" => 2, "nanoseconds" => 1_000_000_000},
                %{"months" => -3, "days" => 0, "nanoseconds" => -500}
              ]
            }
          ]
        }
      ]
    }

    {_schema, [%{columns: [%{type: %{name: :interval, unit: :month_day_nano}} = col]}]} =
      round_trip(json)

    assert byte_size(col.values) == 32
  end

  test "Decimal128 column legacy" do
    json = %{
      "schema" => %{
        "fields" => [
          %{
            "name" => "d",
            "type" => %{
              "name" => "decimal",
              "bitWidth" => 128,
              "precision" => 5,
              "scale" => 2
            },
            "nullable" => true,
            "children" => []
          }
        ]
      },
      "batches" => [
        %{
          "count" => 3,
          "columns" => [
            %{
              "name" => "d",
              "count" => 3,
              "VALIDITY" => [1, 0, 1],
              "DATA" => ["12345", "0", "-99999"]
            }
          ]
        }
      ]
    }

    {_schema, [%{columns: [%{type: %{name: :decimal, bit_width: 128}} = col]}]} = round_trip(json)
    assert col.type.precision == 5
    assert col.type.scale == 2
    assert byte_size(col.values) == 3 * 16
  end

  test "Map<Utf8, Int32> column" do
    json = %{
      "schema" => %{
        "fields" => [
          %{
            "name" => "m",
            "type" => %{"name" => "map", "keysSorted" => false},
            "nullable" => true,
            "children" => [
              %{
                "name" => "entries",
                "type" => %{"name" => "struct"},
                "nullable" => false,
                "children" => [
                  %{
                    "name" => "key",
                    "type" => %{"name" => "utf8"},
                    "nullable" => false,
                    "children" => []
                  },
                  %{
                    "name" => "value",
                    "type" => %{"name" => "int", "bitWidth" => 32, "isSigned" => true},
                    "nullable" => true,
                    "children" => []
                  }
                ]
              }
            ]
          }
        ]
      },
      "batches" => [
        %{
          "count" => 2,
          "columns" => [
            %{
              "name" => "m",
              "count" => 2,
              "VALIDITY" => [1, 1],
              "OFFSET" => [0, 2, 3],
              "children" => [
                %{
                  "name" => "entries",
                  "count" => 3,
                  "VALIDITY" => [1, 1, 1],
                  "children" => [
                    %{
                      "name" => "key",
                      "count" => 3,
                      "VALIDITY" => [1, 1, 1],
                      "OFFSET" => [0, 1, 2, 3],
                      "DATA" => ["a", "b", "c"]
                    },
                    %{
                      "name" => "value",
                      "count" => 3,
                      "VALIDITY" => [1, 1, 1],
                      "DATA" => [10, 20, 30]
                    }
                  ]
                }
              ]
            }
          ]
        }
      ]
    }

    {_schema, [%{columns: [%{type: %{name: :map}} = col]}]} = round_trip(json)
    refute col.type.keys_sorted
  end

  test "Dictionary<Utf8> column with top-level registry" do
    json = %{
      "schema" => %{
        "fields" => [
          %{
            "name" => "d",
            "type" => %{"name" => "utf8"},
            "nullable" => true,
            "children" => [],
            "dictionary" => %{
              "id" => 0,
              "indexType" => %{"name" => "int", "bitWidth" => 32, "isSigned" => true},
              "isOrdered" => false
            }
          }
        ]
      },
      "dictionaries" => [
        %{
          "id" => 0,
          "data" => %{
            "count" => 3,
            "columns" => [
              %{
                "name" => "DICT0",
                "count" => 3,
                "VALIDITY" => [1, 1, 1],
                "OFFSET" => [0, 3, 6, 9],
                "DATA" => ["foo", "bar", "baz"]
              }
            ]
          }
        }
      ],
      "batches" => [
        %{
          "count" => 5,
          "columns" => [
            %{
              "name" => "d",
              "count" => 5,
              "VALIDITY" => [1, 1, 1, 0, 1],
              "DATA" => [0, 1, 2, 0, 1]
            }
          ]
        }
      ]
    }

    {:ok, original} = Json.decode(json)
    assert map_size(original.dictionaries) == 1
    assert %{type: %{name: :utf8}} = Map.fetch!(original.dictionaries, 0)

    [%{columns: [%{dictionary_id: 0, indices: indices}]}] =
      original.batches

    assert %{type: %{name: :int, bit_width: 32, signed: true}} = indices
    assert indices.null_count == 1

    encoded = Json.encode(original.schema, original.batches, original.dictionaries)
    {:ok, redecoded} = Json.decode(IO.iodata_to_binary(encoded))

    assert redecoded.schema == original.schema
    assert redecoded.dictionaries == original.dictionaries
    assert redecoded.batches == original.batches
  end

  test "schema metadata round-trips" do
    json = %{
      "schema" => %{
        "fields" => [
          %{
            "name" => "i",
            "type" => %{"name" => "int", "bitWidth" => 32, "isSigned" => true},
            "nullable" => true,
            "children" => [],
            "metadata" => [%{"key" => "doc", "value" => "row count"}]
          }
        ],
        "metadata" => [%{"key" => "version", "value" => "1"}]
      },
      "batches" => [
        %{
          "count" => 1,
          "columns" => [%{"name" => "i", "count" => 1, "VALIDITY" => [1], "DATA" => [42]}]
        }
      ]
    }

    {schema, _batches} = round_trip(json)
    assert schema.metadata == %{"version" => "1"}
    assert hd(schema.fields).metadata == %{"doc" => "row count"}
  end

  describe "non-finite floats" do
    defp float_payload(values) do
      schema = Arrow.schema([Arrow.field("f", Arrow.Type.float64())])
      column = Arrow.Array.from_list(Arrow.Type.float64(), values)
      {schema, [Arrow.record_batch(schema, [column])]}
    end

    test "a valid NaN or infinity slot has no representation: ArgumentError naming it" do
      for value <- [:nan, :infinity, :neg_infinity] do
        {schema, batches} = float_payload([1.0, nil, value])

        assert_raise ArgumentError,
                     ~r/column "f" slot 2: #{inspect(value)} has no representation/,
                     fn -> Json.encode(schema, batches) end
      end
    end

    test "non-finite bits behind a null are just the placeholder" do
      {schema, [batch]} = float_payload([1.5, nil, 2.5])
      [column] = batch.columns
      <<head::binary-size(8), _::binary-size(8), tail::binary>> = column.values

      nan_behind_null = %{
        column
        | values: <<head::binary, 0x7FF8000000000000::little-64, tail::binary>>
      }

      json =
        schema |> Json.encode([%{batch | columns: [nan_behind_null]}]) |> IO.iodata_to_binary()

      assert %{"batches" => [%{"columns" => [%{"DATA" => [1.5, +0.0, 2.5]}]}]} =
               JSON.decode!(json)

      {:ok, %{batches: [%{columns: [decoded]}]}} = Json.decode(json)
      assert Arrow.Array.to_list(decoded) == [1.5, nil, 2.5]
    end

    test "decode rejects anything but a number in float DATA as malformed" do
      doc = fn data ->
        %{
          "schema" => %{
            "fields" => [
              %{
                "name" => "f",
                "type" => %{"name" => "floatingpoint", "precision" => "DOUBLE"},
                "nullable" => true,
                "children" => []
              }
            ]
          },
          "batches" => [
            %{
              "count" => 1,
              "columns" => [%{"name" => "f", "count" => 1, "VALIDITY" => [1], "DATA" => data}]
            }
          ]
        }
      end

      for bad <- ["NaN", "Infinity", "-Infinity", "inf", nil, true] do
        assert {:error, %Arrow.DecodeError{kind: :malformed, message: message}} =
                 Json.decode(doc.([bad]))

        assert message =~ "floating point DATA must be JSON numbers"
      end

      # Bare NaN / Infinity tokens are not JSON at all.
      for token <- ["NaN", "Infinity", "-Infinity"] do
        text = doc.([0.5]) |> JSON.encode!() |> String.replace("0.5", token)

        assert {:error, %Arrow.DecodeError{kind: :malformed, message: "invalid JSON: " <> _}} =
                 Json.decode(text)
      end

      # Integers and numeric strings are still accepted as floats.
      assert {:ok, %{batches: [%{columns: [column]}]}} = Json.decode(doc.([3]))
      assert Arrow.Array.to_list(column) == [3.0]
      assert {:ok, %{batches: [%{columns: [column]}]}} = Json.decode(doc.(["1.25"]))
      assert Arrow.Array.to_list(column) == [1.25]
    end
  end

  describe "built-in JSON codec" do
    test "encode/3 returns iodata that is valid JSON, with no JSON library loaded by the library" do
      schema = Arrow.schema([Arrow.field("i", Arrow.Type.int32())])
      batch = Arrow.record_batch(schema, [Arrow.Array.from_list(Arrow.Type.int32(), [1, nil])])

      encoded = Json.encode(schema, [batch])
      assert is_list(encoded) or is_binary(encoded)

      assert JSON.decode!(IO.iodata_to_binary(encoded)) == %{
               "schema" => %{
                 "fields" => [
                   %{
                     "name" => "i",
                     "type" => %{"name" => "int", "bitWidth" => 32, "isSigned" => true},
                     "nullable" => true,
                     "children" => []
                   }
                 ]
               },
               "batches" => [
                 %{
                   "count" => 2,
                   "columns" => [
                     %{"name" => "i", "count" => 2, "VALIDITY" => [1, 0], "DATA" => [1, 0]}
                   ]
                 }
               ]
             }

      refute :jason in Application.spec(:arrow, :applications)
    end

    test "invalid JSON is a :malformed DecodeError that says where" do
      for {text, detail} <- [
            {"{", "unexpected end of input at position 1"},
            {"", "unexpected end of input at position 0"},
            {~s({"schema": nope}), "unexpected byte \"o\" at position 12"},
            {<<"{\"schema\": \"", 255, "\"}">>, "unexpected byte <<255>> at position 12"},
            {"[1e999]", ~s(unexpected sequence "1.0e999" at position 1)}
          ] do
        assert {:error, %Arrow.DecodeError{kind: :malformed, message: message}} =
                 Json.decode(text)

        assert message == "invalid JSON: " <> detail
        assert_raise Arrow.DecodeError, message, fn -> Json.decode!(text) end
      end
    end

    test "JSON that is not an object, or has no schema, is malformed" do
      for text <- ["[]", "1", ~s("schema"), "null", "{}"] do
        assert {:error, %Arrow.DecodeError{kind: :malformed}} = Json.decode(text)
      end
    end

    test "integers beyond 64 bits survive as numbers and as strings" do
      big =
        57_896_044_618_658_097_711_785_492_504_343_953_926_634_992_332_820_282_019_728_792_003_956_564_819_967

      type = Arrow.Type.decimal(256, 76, 0)
      schema = Arrow.schema([Arrow.field("d", type)])
      values = [big, -big - 1, 0, nil]
      # Out of the type's 76-digit precision, so built by hand: what matters
      # here is the full 256-bit range.
      column =
        Arrow.Array.new(type,
          length: 4,
          null_count: 1,
          validity: <<0b0111>>,
          values: Arrow.Buffer.pack_primitive(values, :int256)
        )

      json =
        schema |> Json.encode([Arrow.record_batch(schema, [column])]) |> IO.iodata_to_binary()

      # The format writes decimals as strings.
      assert json =~ ~s("#{big}")
      {:ok, %{batches: [%{columns: [decoded]}]}} = Json.decode(json)
      assert decoded == column

      # A producer that writes them as bare JSON numbers is read exactly too.
      {:ok, %{batches: [%{columns: [decoded]}]}} =
        Json.decode(String.replace(json, ~s("#{big}"), "#{big}"))

      assert Arrow.Array.to_list(decoded) == values
    end

    test "floats round-trip exactly" do
      values = [
        0.1,
        1.0e-5,
        5.0e-324,
        1.7976931348623157e308,
        -0.0,
        123_456.789,
        1.0e22,
        0.30000000000000004
      ]

      schema = Arrow.schema([Arrow.field("f", Arrow.Type.float64())])
      column = Arrow.Array.from_list(Arrow.Type.float64(), values)

      json =
        schema |> Json.encode([Arrow.record_batch(schema, [column])]) |> IO.iodata_to_binary()

      {:ok, %{batches: [%{columns: [decoded]}]}} = Json.decode(json)
      assert decoded.values == column.values
    end

    test "an out-of-range integer in DATA is malformed, not silently wrapped" do
      doc = %{
        "schema" => %{
          "fields" => [
            %{
              "name" => "i",
              "type" => %{"name" => "int", "bitWidth" => 8, "isSigned" => true},
              "nullable" => true,
              "children" => []
            }
          ]
        },
        "batches" => [
          %{
            "count" => 1,
            "columns" => [%{"name" => "i", "count" => 1, "VALIDITY" => [1], "DATA" => [300]}]
          }
        ]
      }

      assert {:error, %Arrow.DecodeError{kind: :malformed, message: message}} = Json.decode(doc)
      assert message =~ "slot 0: 300 is not a valid :int8 value"
    end
  end

  describe "deterministic output" do
    test "dictionaries are written in ascending id order, whatever the registry's order" do
      ids = Enum.shuffle(1..40) ++ [0, 1000, 77]

      fields =
        for id <- ids do
          Arrow.field("c#{id}", Arrow.Type.utf8(),
            dictionary: Arrow.dictionary_encoding(id, Arrow.Type.int8())
          )
        end

      schema = Arrow.schema(fields)

      {indices, _} =
        Arrow.Array.dictionary_from_list(Arrow.Type.utf8(), ["a"], index_type: Arrow.Type.int8())

      batch = Arrow.record_batch(schema, for(id <- ids, do: Arrow.Array.dictionary(id, indices)))
      dictionaries = Map.new(ids, &{&1, Arrow.Array.from_list(Arrow.Type.utf8(), ["v#{&1}"])})
      # More than 32 keys: a large map, whose iteration order is not by key.
      refute Map.keys(dictionaries) == Enum.sort(ids)

      json = schema |> Json.encode([batch], dictionaries) |> IO.iodata_to_binary()
      written = for d <- JSON.decode!(json)["dictionaries"], do: d["id"]
      assert written == Enum.sort(ids)

      {:ok, decoded} = Json.decode(json)
      assert decoded.dictionaries == dictionaries
    end

    test "metadata is written in key order" do
      metadata = Map.new(1..40, &{"k#{&1}", "v"})

      schema =
        Arrow.schema([Arrow.field("i", Arrow.Type.int8(), metadata: metadata)],
          metadata: metadata
        )

      doc = schema |> Json.encode([]) |> IO.iodata_to_binary() |> JSON.decode!()

      sorted = Enum.sort(Map.keys(metadata))
      assert Enum.map(doc["schema"]["metadata"], & &1["key"]) == sorted
      assert Enum.map(hd(doc["schema"]["fields"])["metadata"], & &1["key"]) == sorted
    end
  end
end
