# 3835 - divisibleby rejects a valid escaped %% string operand

- Issue: https://github.com/weirdbricks/krikri/issues/3835
- Source: audit sweep of src/krikri/krikri_jinja_filters.cr (kind: engine); no role
- Class: tier-1 behaviour (test verdicts)

`divisibleby` on a string operand applies Python's `%`-formatting, so
`'%%%s' is divisibleby(2)` formats `'%%%s' % 2` to `'%s'` (the `%%` pair
is an escaped literal percent, `%s` consumes the divisor) and compares
the resulting string to `0` - always false. krikri scanned for a single
`%` not adjacent to another `%`, found none in `'%%%s'` (every `%` there
sits next to a `%`), and raised "not all arguments converted during
string formatting" instead of answering false.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.