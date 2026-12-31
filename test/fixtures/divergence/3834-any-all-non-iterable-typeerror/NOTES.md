# 3834 - any/all tests return false instead of raising TypeError on non-iterables

- Issue: https://github.com/weirdbricks/krikri/issues/3834
- Class: test-plugin error parity (audit sweep of `src/krikri/krikri_jinja_filters.cr`, no role)

## What diverged

Ansible registers Python's builtin `any`/`all` directly as test plugins
(`plugins/test/core.py`'s `'any': any, 'all': all`), so a non-iterable
operand reaches the builtin and its `TypeError` becomes the test plugin's
failure:

- real 2.21.6: task fails with `The test plugin 'ansible.builtin.any'
  failed: 'int' object is not iterable`
- krikri:      `msg: false` - the tests coerced every non-array operand to
  an empty collection and answered `false`/`true` from it.

The fix raises the builtin's own TypeError wording inside the plugin wrapper
for int, bool, NoneType, float and the decimal-string bigint sentinel; the
int/bool/NoneType/float variants and the `all` spelling are pinned by the
unit test in `test/unit/krikri_jinja_filters_test.cr`.

String and mapping operands are iterable in Python and keep krikri's current
empty-collection verdict here on purpose: iterating their characters/keys is
the sibling issues #3833/#3832's own fix, not this one's.

## Fixture

The issue's minimal playbook verbatim: `{{ 5 is any }}` in a `debug` msg
fails the task at argument-finalization time.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 (env.txt drops this box's CryptographyDeprecationWarning
capture noise); the tool's `exit_code.txt` pins real's rc=2 for the failed
task, which the replay asserts alongside the transcript.