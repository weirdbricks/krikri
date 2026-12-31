# 3831 - subset/superset accept unhashable elements

- Issue: https://github.com/weirdbricks/krikri/issues/3831
- Class: test-plugin error parity (audit sweep of `src/krikri/krikri_jinja_filters.cr`, no role)

## What diverged

ansible-core registers `subset`/`superset` (plus the `issubset`/`issuperset`
aliases) as `plugins/test/mathstuff.py`'s `issubset(a, b)` /
`issuperset(a, b)`, literally `set(a) <= set(b)` / `set(a) >= set(b)`.
Python's `set()` hashes every iterated element and raises its TypeError for
an unhashable list/dict element, which the test plugin wrapper reports:

- real 2.21.6: task fails with `The test plugin 'ansible.builtin.subset'
  failed: unhashable type: '_AnsibleLazyTemplateList'`
- krikri:      `msg: true` - elements were compared with array equality
  instead of being hashed as Python sets require.

The fix makes the shared `VariableSubstitutor::FilterCore.test_operand_items`
reject a list/dict element with Python's `unhashable type: ...` wording for
the lazy container class, so both the krikri-jinja engine registrations and
the hand-rolled `ConditionalEvaluator` wrap it as the test plugin failure
naming the test as written.

## Fixture

The issue's minimal playbook verbatim: `{{ [[1]] is subset([[1]]) }}` in a
`debug` msg fails the task at argument-finalization time.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 (env.txt drops this box's CryptographyDeprecationWarning
capture noise); the tool's `exit_code.txt` pins real's rc=2 for the failed
task, which the replay asserts alongside the transcript.
