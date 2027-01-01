# #3898 - log and pow reject NaN where CPython propagates it

- Issue: https://github.com/weirdbricks/krikri/issues/3898
- Filter: `ansible.builtin.log`, `ansible.builtin.pow`
  (`FilterCore.log_value`, `FilterCore.pow`)
- Class: error vs value (raises "math domain error" where CPython returns NaN)

## What diverged

`FilterCore.log_value` guarded input with `num > 0.0`, and `FilterCore.pow`
guarded a negative base with `exp != exp.trunc`; both are true for NaN, so a
NaN value or exponent raised "math domain error". CPython's `math.log(nan)`
returns nan (the `x <= 0` check passes), and `math.pow(-2.0, nan)` returns
nan because NaN is not a finite non-integer exponent. Real 2.21.6 renders all
four values as `NaN`.

## Fixture

A single debug task evaluates `'NaN' | from_json | log`, `log(8)`,
`log('NaN' | from_json)` and `'-2' | from_json | pow('NaN' | from_json)`.
`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
