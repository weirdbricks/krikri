# 3650 - py_raw_type_name leaks Crystal class names

- Issue: https://github.com/weirdbricks/krikri/issues/3650
- Class: native filter error wording / boxed Python type names

## What diverged

`missing | default('x', range(2))` fails the boolean argument type check in
`ansible.builtin.default`. Real ansible-core 2.21.6 reports the value's Python
type name (`not 'range'`), while krikri's `py_raw_type_name` fell through to
Crystal class names for boxed values (and the range-as-list coercion turned the
fallback argument into a list before the filter ran). Fixed by mapping all
boxed value types to their Python names and leaving range-aware filter
arguments unconverted.
