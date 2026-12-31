# 3812 - combinations/permutations coerce a non-int `r` instead of raising TypeError

- Issue: https://github.com/weirdbricks/krikri/issues/3812
- Source: audit sweep of src/krikri/krikri_jinja_filters.cr (kind: engine); no role
- Class: tier-1 behaviour (wrong value, swallowed filter error)

Real ansible's `combinations`/`permutations` filters are Python's own
`itertools` functions, so `r` goes through `operator.index()`: only ints
pass (bool included as the int subclass it is), an int wider than
CPython's `Py_ssize_t` then fails the conversion with OverflowError, and
every other type raises TypeError - `combinations` names each rejecting
type ('str'/'float'/'NoneType' object cannot be interpreted as an
integer), `permutations` uses one wording ("Expected int as r") but keeps
`None` as its full-length default. krikri's single native registration
coerced anything non-int via `as_i64?`/`as_f?` to 0, so
`[1,2,3] | combinations('2')` returned `[[]]` instead of failing, and
`permutations(None)` returned `[[]]` instead of the full permutations.
The hand-rolled dispatch's negative-r pre-check also intercepted negative
floats with "r must be non-negative", hiding the type error Python raises
for them; the check now covers ints only.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.