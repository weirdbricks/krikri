# 3864 - divisibleby skips CPython operand-validation errors

- Issue: https://github.com/weirdbricks/krikri/issues/3864
- Source: audit sweep of src/krikri/krikri_jinja_filters.cr (kind: engine); no role
- Class: tier-1 behaviour (test verdicts)

`divisibleby` on a string operand applies Python's `%`-formatting, so
CPython's operand checks run before the formatted string is compared with
0. Real ansible-core 2.21.6 fails each of these shapes with the divisibleby
test-plugin failure: a mapping key (`%(a)s`) with a non-mapping divisor raises
"format requires a mapping", `%d` with a str divisor raises `%d format: a
real number is required, not str`, and `%*s` with only one argument raises
"not enough arguments for format string". The scan now performs the same
left-to-right operand checks instead of returning false as soon as it sees a
conversion.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
