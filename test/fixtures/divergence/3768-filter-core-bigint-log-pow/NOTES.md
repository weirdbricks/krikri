# #3768 - filter_core: real_number narrows big integers to Float64

Issue: https://github.com/weirdbricks/krikri/issues/3768

`FilterCore`'s numeric coercion for `log` and `pow` converted a marked
bigint through `BigInt#to_f` before calling the math function. A value
wider than Float64 (`10 ** 400`) overflowed to `Infinity` for both
filters. Real ansible-core 2.21.6 uses Python's `math.log`, whose
`loghelper` handles arbitrary-precision ints via `_PyLong_Frexp`
(`921.0340371976182`), while `math.pow` converts through `float()` and
raises `OverflowError: int too large to convert to float` (surfaced as
`The filter plugin 'ansible.builtin.pow' failed: int too large to convert
to float`, recap `ignored=1`).
