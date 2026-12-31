# 3833 - any/all tests ignore string operands instead of iterating characters

- Issue: https://github.com/weirdbricks/krikri/issues/3833
- Class: test-plugin parity (audit sweep of `src/krikri/krikri_jinja_filters.cr`,
  no role)

## What diverged

Ansible registers Python's builtin `any`/`all` directly as test plugins
(`plugins/test/core.py`'s `'any': any, 'all': all`), and Python iterates a
`str` over its characters, so a string operand's verdict comes from its
characters:

- real 2.21.6: `'abc' is all` and `'abc' is any` are True, `'' is any` is
  False, `'' is all` is True
- krikri:      `msg: True False False True` - the tests coerced every
  non-array operand to an empty collection, so a non-empty string answered
  `any` false while `''` answered `all` true.

The fix iterates the string's characters in the shared `any_all_items`
helper (`src/krikri/krikri_jinja_filters.cr`), the same spot #3834's
non-iterable TypeError fix landed in. The bigint sentinel string keeps
#3834's int TypeError (the sentinel check runs before character iteration);
mapping operands stay #3832's lane.

## Fixture

The issue's minimal playbook verbatim: a single `debug` whose msg carries
all four verdicts in one expression.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 (env.txt drops this box's CryptographyDeprecationWarning
capture noise); the task succeeds, so no exit_code.txt is recorded.