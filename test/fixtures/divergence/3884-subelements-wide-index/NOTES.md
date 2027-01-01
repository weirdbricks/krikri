# Issue #3884

- Issue: https://github.com/weirdbricks/krikri/issues/3884
- Diverged: `subelements(['a', 18446744073709551616])` over a list or string
  value failed here with a subscript TypeError ("list indices must be
  integers or slices, not int" / "string indices must be integers, not
  'int'"), where real ansible-core 2.21.6 raises the index-conversion
  overflow IndexError "cannot fit 'int' into an index-sized integer".
- Why: a wide literal arrives as a BIGINT_SENTINEL_PREFIX-marked string
  (an integer too wide for Int64), and `subelements_int_index` recognised
  only Int64 and Bool fields, so the sentinel fell through to the
  non-integer subscript failure.
- Fix: `subelements_int_index` now treats a marked bigint as the Python
  int it is; if its digits fit Int64 it indexes with them, otherwise it
  raises CPython's "cannot fit 'int' into an index-sized integer" failure.

Expected transcript captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
