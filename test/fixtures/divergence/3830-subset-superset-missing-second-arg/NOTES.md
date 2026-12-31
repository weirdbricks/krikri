# 3830 - subset/superset default the missing second argument

- Issue: https://github.com/weirdbricks/krikri/issues/3830
- Class: test-semantics parity (audit sweep of `src/krikri/krikri_jinja_filters.cr`, no role)

## What diverged

ansible-core registers `subset`/`superset` (plus the `issubset`/`issuperset`
aliases) as `plugins/test/mathstuff.py`'s `issubset(a, b)` / `issuperset(a, b)`,
which are literally `set(a) <= set(b)` / `set(a) >= set(b)`. The second operand
is a required positional argument, so `{{ [1] is subset }}` (no second operand)
makes CPython raise `TypeError: issubset() missing 1 required positional
argument: 'b'` at call time - before either `set()` runs. Ansible wraps it as
`The test plugin 'ansible.builtin.subset' failed: issubset() missing 1 required
positional argument: 'b'` and the task fails (rc=2).

krikri defaulted the missing operand to `[]` and answered a boolean, so
`{{ [1] is subset }}` rendered `false` and the task succeeded.

## The fix

The krikri-jinja registrations for `subset`/`issubset`/`superset`/`issuperset`
now raise that same test-plugin failure when the second operand is absent (no
positional argument and no `b` keyword), instead of defaulting it to `[]`. The
operand iteration (`VariableSubstitutor::FilterCore.test_operand_items`) is
untouched - the iterable-coercion and non-iterable-raise behavior belong to
sibling issues #3828/#3829/#3831. A bare `is subset` inside a `when:` reaches
the same registrations through `ConditionalEvaluator`'s generic `is`-test
fallback (its `REGEX_SUBSET_TEST` only matches the parenthesized form), so both
evaluators surface the identical failure.

## Fixture

The issue's minimal playbook verbatim: a `debug` msg of `{{ [1] is subset }}`.
`expected.out` and `exit_code.txt` (rc=2) were captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6 (env.txt drops this
box's CryptographyDeprecationWarning capture noise).