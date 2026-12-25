# 3511 - community.general.json_query: to_array/to_string/to_number and slice edges

- Issue: https://github.com/weirdbricks/krikri/issues/3511
- Class: output gap (jmespath.py value edges)

## What diverged

`to_array()` wrapped an existing array in another array, `to_string()`
serialized non-ASCII text unescaped and with spaces after separators, and
`to_number()` converted an integer wider than Int64 to a Float64. Slices
with an omitted step (`foo[1:2:]`, `foo[::]`, `foo[::2]`) failed to parse.

## What real does

jmespath 1.0.1 returns an existing list unchanged from `to_array()`,
serializes non-strings from `to_string()` with Python's `json.dumps(...,
separators=(',', ':'), default=str)` (ensure_ascii defaults to True, so
`é` becomes `\u00e9`), and keeps `to_number()`'s integer result as an
arbitrary-precision Python int. Its parser treats omitted slice bounds and
step as `None`.

## Coverage

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`. Every value is a literal or from a play var, so
the documented tag limits in `3511-json-query-errors` do not apply.
