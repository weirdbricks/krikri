# 3828 - subset/superset ignore string and dict operands

- Issue: https://github.com/weirdbricks/krikri/issues/3828
- Class: test-semantics parity (audit sweep of `src/krikri/krikri_jinja_filters.cr`, no role)

## What diverged

ansible-core registers `subset`/`superset` (plus the `issubset`/`issuperset`
aliases) as `plugins/test/mathstuff.py`'s `issubset(a, b)` /
`issuperset(a, b)`, which are literally `set(a) <= set(b)` /
`set(a) >= set(b)`. Python's `set()` iterates a string's characters and a
mapping's keys, so each of the issue's four operands compares a non-empty set
and answers False:

- `'abc' is subset('ab')`       -> `set('abc') <= set('ab')` -> False
- `'ab' is superset('abc')`     -> `set('ab') >= set('abc')` -> False
- `{'a': 1} is subset(['b'])`   -> `{'a'} <= {'b'}`          -> False
- `['b'] is superset({'a': 1})` -> `{'b'} >= {'a'}`          -> False

krikri coerced every non-array operand to `[]` (`value.as_a? || []`), so both
sides compared as empty collections and `all?` answered True for all four.

## The fix

A new `VariableSubstitutor::FilterCore.test_operand_items` reuses the set
filters' `iterable_set_items` (array elements / string characters / mapping
keys - what Python's `set()` iterates) with an empty-list fallback for
non-iterables, and BOTH the krikri-jinja engine registrations
(`krikri_jinja_filters.cr`) and the hand-rolled `ConditionalEvaluator`
(`conditional_evaluator.cr`) run subset / superset over it, so the two engines
cannot drift (AGENTS.md's two-evaluators rule). Non-iterable operands
(int/bool/none/float/bigint) keep the historical empty-collection coercion
here on purpose: raising `'int' object is not iterable` is sibling issues
#3829/#3830/#3831's fix, not this one's.

## Fixture

The issue's minimal playbook verbatim: a `debug` msg of four
`{{ ... is subset/superset(...) }}` strings. `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6 (env.txt drops this
box's CryptographyDeprecationWarning capture noise); the task succeeds (rc=0),
so no exit_code.txt is recorded.