# 3901 - rekey_on_member keeps bool and int keys distinct where Python dicts collide them

- Issue: https://github.com/weirdbricks/krikri/issues/3901
- Source: audit sweep of src/krikri/variable_substitutor/filter_core.cr (kind: filter_core)
- Class: Python dict key equality

`rekey_on_member` promotes each item's `member` value to a dict key.
CPython dicts treat `True` and `1` (and `1.0`) as the same key, so
`[{'k': true}, {'k': 1}]` raises `Key 1 is not unique, cannot convert to
dict.` krikri compared the type-tagged marked-key strings (`\u0000b:true`
vs `\u0000i:1`), so both entries survived.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 (env.txt drops this box's CryptographyDeprecationWarning
capture noise).
