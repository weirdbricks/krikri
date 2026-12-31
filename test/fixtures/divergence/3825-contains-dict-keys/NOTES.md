# 3825 - contains stringifies dict keys instead of native membership

- Issue: https://github.com/weirdbricks/krikri/issues/3825
- Source: audit sweep of src/krikri/krikri_jinja_filters.cr (kind: engine); no role
- Class: tier-1 behaviour (test verdicts)

Real ansible's `contains` test is Python's `item in value`: against a dict
it matches the keys natively, so `{1: 'x'} is contains(1)` is True while
`{'1': 'x'} is contains(1)` is False, `True` and `1` hash equal against
each other's keys, `1.0` matches int key `1`, and `none` matches only a
real None key - never the string "None". krikri's test plugin instead
asked `has_key?(str(item))`, so an int key `1` never matched the int
needle `1` and a None needle matched the string key "None".

The fix looks the needle up with the same candidate key encodings the
engine's `in` operator uses (type-preserving marker, True/1 alternate,
numeric-string alternate) instead of stringifying it.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.