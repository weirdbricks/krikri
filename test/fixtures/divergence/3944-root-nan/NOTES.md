# #3944 - root rejects NaN where CPython propagates it

- Issue: https://github.com/weirdbricks/krikri/issues/3944
- Filter: `ansible.builtin.root` (`mathstuff.inversepower`)
- Class: error vs value (raises "math domain error" where CPython returns NaN)

## What diverged

`root` treated any NaN result as a domain error. CPython's `math.sqrt(nan)`
and `math.pow(4.0, nan)` return nan with no error; only a finite negative
base with a non-integer exponent (or zero base with a negative exponent) is
a domain error.

## Fixture

Two debug tasks evaluate a NaN input through the default root and a NaN root
base; real 2.21.6 renders both as `NaN`. `expected.out` was captured from
real ansible-core 2.21.6 with `bin/krikri-capture-case`.
