# Issue #3897

- Issue: https://github.com/weirdbricks/krikri/issues/3897
- Diverged: CPython's `math.pow` returns IEEE specials directly when either
  operand is non-finite (`2.0 | pow(inf)` -> `Infinity`,
  `-2.0 | pow(-inf)` -> `0.0`, `inf | pow(0)` -> `1.0`), while krikri's
  `FilterCore.pow` raised `math range error` for any infinite result,
  including those from infinite operands.
- Why: CPython's `math_pow_impl` only applies the libm NaN/Infinity error
  checks on the finite**finite branch; non-finite operands go through its
  explicit IEEE special-case table.
- Fix: match CPython's special-case handling for non-finite operands and keep
  domain/range errors limited to finite**finite results.

Expected transcript captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
