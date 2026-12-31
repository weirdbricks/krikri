# 3829 - subset/superset accept non-iterable operands

- Issue: https://github.com/weirdbricks/krikri/issues/3829
- Class: test-plugin error parity (audit sweep of `src/krikri/krikri_jinja_filters.cr`, no role)

## What diverged

ansible-core registers `subset`/`superset` (plus the `issubset`/`issuperset`
aliases) as `plugins/test/mathstuff.py`'s `issubset(a, b)` /
`issuperset(a, b)`, literally `set(a) <= set(b)` / `set(a) >= set(b)`.
Python's `set()` raises its TypeError for a non-iterable operand, and the
test plugin wrapper reports it:

- real 2.21.6: task fails with `The test plugin 'ansible.builtin.subset'
  failed: 'int' object is not iterable`
- krikri:      `msg: true` - the tests coerced every non-iterable operand
  to `[]` (#3828's empty-list fallback) and answered from the empty-set
  comparison.

The fix raises Python's own `set()` TypeError wording (int, bool, NoneType,
float and the bigint sentinel) from the shared
`VariableSubstitutor::FilterCore.test_operand_items`; BOTH the krikri-jinja
engine registrations and the hand-rolled `ConditionalEvaluator` wrap it as
the test plugin failure naming the test as written (`is issubset` reports
`ansible.builtin.issubset`). Python evaluates `set(a)` before `set(b)`, so
the tested value's type is the one reported when both operands are
non-iterable. The right-operand, bool/NoneType/float/bigint and
`issubset`/`issuperset` spellings are pinned by the unit tests in
`test/unit/krikri_jinja_filters_test.cr` and
`test/unit/conditional_evaluator_test.cr`.

## Fixture

The issue's minimal playbook verbatim: `{{ 5 is subset([1]) }}` in a
`debug` msg fails the task at argument-finalization time.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 (env.txt drops this box's CryptographyDeprecationWarning
capture noise); the tool's `exit_code.txt` pins real's rc=2 for the failed
task, which the replay asserts alongside the transcript.