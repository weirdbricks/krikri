# 3681 - literal-array slice with a non-integer bound falls back to literal parsing

- Issue: https://github.com/weirdbricks/krikri/issues/3681
- Class: expression evaluator bracket dispatch

## What diverged

`[1,2,3][ns:]` with `ns` a string was classified as a literal array by
`literal_array_expr?` (starts with `[` and ends with `]`). When the Jinja
engine raised Python's slice TypeError for the non-integer bound, the rescue
fell back to `parse_literal_array(expr)`, which parsed the whole text as a
literal and returned `[1, 2, null]` instead of failing the task.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
