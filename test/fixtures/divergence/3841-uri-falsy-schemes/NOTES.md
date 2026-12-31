# 3841 - a falsy `schemes` argument disables scheme filtering

- Issue: https://github.com/weirdbricks/krikri/issues/3841
- Source: audit sweep of src/krikri/krikri_jinja_filters.cr (kind: engine); no role
- Class: tier-1 behaviour (test verdicts)

Real ansible's `is_uri` is `not schemes or x.scheme in schemes` (plus the
urlparse try/except), so any falsy `schemes` argument - empty list, empty
mapping, empty string, `false`, `0` - short-circuits to True for every
parseable URI. krikri's `uri_test` entered the membership branch whenever
`schemes` was non-nil and answered false for all of them (empty
collection: no member; `false`/`0`: not a string/array/mapping).

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.