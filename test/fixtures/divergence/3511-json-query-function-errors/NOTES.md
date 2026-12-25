# 3511 - json_query: remaining jmespath.py function type errors

- Issue: https://github.com/weirdbricks/krikri/issues/3511
- Class: output gap (function type checks and Python equality edges)

## What diverged

The error-text fix for #3511 left several function type checks on the old
`Invalid jmespath expression: ... requires ...` wording, let `merge()`
silently ignore non-object arguments, rejected `sort_by()`/`map()` non-expref
arguments with krikri's own wording, returned NaN for `avg([])`, returned an
Int64 for a float `sum()`, and used JSON equality instead of Python's `in`
equality for `contains()` on arrays (bools compare equal to 0/1, recursively
in nested containers).

## What real does

community.general's `json_query` runs jmespath 1.0.1 and wraps its
JMESPathTypeError text under `JMESPathError in json_query filter plugin:`;
a Python TypeError/ValueError escaping jmespath.search (such as merge's
dict.update on a non-object argument) prints under `Error in jmespath.search
in json_query filter plugin:`. `avg([])` returns None, `sum([1.0, 2])`
returns 3.0, and `contains([true], 1)` / `contains([[true]], [1])` are true
because Python's `search in subject` uses Python equality.

## Coverage

`expected.out` was captured from real ansible-core 2.21.6 with
community.general 12.5.0 using `bin/krikri-capture-case`. The tag wording
cases stay in `3511-json-query-errors`; every probe here is a literal or plain
expression so the known tag limits do not apply.
