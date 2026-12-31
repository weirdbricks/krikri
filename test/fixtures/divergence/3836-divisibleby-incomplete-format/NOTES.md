# 3836 - divisibleby returns false for incomplete string format instead of raising

- Issue: https://github.com/weirdbricks/krikri/issues/3836
- Source: audit sweep of src/krikri/krikri_jinja_filters.cr (kind: engine); no role
- Class: tier-1 behaviour (test verdicts)

`divisibleby` on a string operand applies Python's `%`-formatting, and
CPython rejects a format whose conversions never complete - a trailing
lone `%`, or flags/width/precision digits that run out of string - with
`ValueError: incomplete format` before it ever looks at the divisor, so
real ansible fails the task with the divisibleby test-plugin failure
"incomplete format". #3835's scan kept the no-conversion outcome for a
trailing lone `%`, so krikri raised "not all arguments converted during
string formatting" instead (and returned false before #3835). The scan
now walks the conversion prefix (flags, width, precision, length
modifier) the way CPython does and raises "incomplete format" when the
string ends mid-conversion.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.