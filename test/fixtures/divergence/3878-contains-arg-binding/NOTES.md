# 3878 - contains: keyword binding and excess positional arguments

- Issue: https://github.com/weirdbricks/krikri/issues/3878
- Source: audit sweep of src/krikri/krikri_jinja_filters.cr; no role
- Class: test-plugin argument binding (tier-1 behaviour)

Ansible's `contains` test is `def contains(seq, value): return value in seq`
and Jinja invokes a test with the tested value as the first positional, so
`value` binds from a single extra positional or the `value=` keyword:

- `{{ [1, 2] is contains(value=1) }}` -> `true`
- `{{ [1] is contains(1, 2) }}` fails with Python's `contains() takes 2
  positional arguments but 3 were given`
- `{{ [1] is contains(foo=1) }}` fails with `contains() got an unexpected
  keyword argument 'foo'`
- `{{ [1] is contains(1, value=1) }}` fails with `contains() got multiple
  values for argument 'value'`
- `{{ [1] is contains(seq=1) }}` fails with `contains() got multiple values
  for argument 'seq'`

krikri previously ignored kwargs (raising the missing-argument error for the
first) and silently used only the first positional (dropping `2`).

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6; the failing tasks use `ignore_errors: true` so the
transcript pins every error and the recap.
