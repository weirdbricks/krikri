# #3811 - pow defaults a missing exponent instead of raising

- Issue: https://github.com/weirdbricks/krikri/issues/3811
- Filter: `pow` (`KrikriJinjaFilters` native registration)

Ansible's `pow` filter is CPython's `power(x, y)`: the piped value is `x`
and the exponent `y` is a required positional argument. Real ansible-core
2.21.6 therefore fails `{{ 2 | pow }}` at argument binding with the filter
plugin failure `power() missing 1 required positional argument: 'y'`, while
krikri defaulted the missing exponent to `0` and rendered `2 ** 0 == 1.0` as
a successful task.

The native registration now raises the binding failure instead of supplying
a `0` default. (The sibling keyword-reading aspect - `pow` reading `x`
instead of `y` - is issue #3810 and is deliberately not touched here.)

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`; krikri output is never used as the recording.