# SPDX-FileCopyrightText: None
#
# SPDX-License-Identifier: CC0-1.0
[
  # Generated FlatBuffers codec: the scalar checks it emits cover every
  # FlatBuffers scalar kind, and the Arrow schemas only use some of them.
  # The unreachable branches come from the code generator, not from
  # hand-written code.
  {"lib/arrow/ipc/flatbuf.ex", :pattern_match},
  {"lib/arrow/ipc/flatbuf.ex", :exact_compare}
]
