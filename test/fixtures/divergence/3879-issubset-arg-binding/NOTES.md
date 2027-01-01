# 3879 - issubset/issuperset ignore Python argument binding

- Issue: https://github.com/weirdbricks/krikri/issues/3879
- Class: test-semantics parity (audit sweep of `src/krikri/krikri_jinja_filters.cr`, no role)

## What diverged

ansible-core registers `subset`/`superset` (plus the `issubset`/`issuperset`
aliases) as `plugins/test/mathstuff.py`'s `issubset(a, b)` / `issuperset(a, b)`.
Jinja passes the tested value positionally as `a`, so CPython's argument
binding rejects:

- `{{ [1] is issubset(a=[1]) }}` with `issubset() got multiple values for
  argument 'a'` (the value already fills `a`),
- `{{ [1] is issubset(1, 2) }}` with `issubset() takes 2 positional arguments
  but 3 were given`,
- and the same calls for `issuperset`.

krikri read `args[0]? || kwargs["b"]?`, ignoring any `a=` keyword and any
extra positional, and reported a missing `b` for the first or silently used
the first extra argument for the second. Live-verified against ansible-core
2.21.6.

## The fix

The `subset`/`issubset`/`superset`/`issuperset` registrations now reproduce
CPython's binding order: unknown keywords in insertion order, then duplicate
positional/keyword bindings, then too many positionals, then the missing
required `b`, all as the `The test plugin 'ansible.builtin.<name>' failed:`
failure before either `set()` runs.

## Fixture

The issue's failing calls as `debug` tasks with `ignore_errors: true` so the
transcript pins all four failures and the recap. `expected.out` was captured
with `bin/krikri-capture-case` from real ansible-core 2.21.6 (env.txt drops
this box's CryptographyDeprecationWarning capture noise); all tasks ignore
their failure, so real exits 0 and no exit_code.txt is needed.
