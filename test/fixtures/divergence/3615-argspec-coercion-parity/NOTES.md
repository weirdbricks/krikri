# #3615 - argspec coercion parity edges

- Issue: https://github.com/weirdbricks/krikri/issues/3615
- Class: tier 1 behaviour (coercion/validation edge cases)

Covers quoted YAML strings that look like native/JSON values staying `str`
(`timeout: "true"`, `status_code: "[1,2]"`, `headers: "[1,2]"`), Python
`repr` quoting in int conversion errors, the uncaught `OverflowError` for
Decimal Infinity spellings, Python float formatting for tiny native values,
PEP 515 underscore floats, and the exact-case `'True'`/`'False'` bool-choice
rewrite.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
