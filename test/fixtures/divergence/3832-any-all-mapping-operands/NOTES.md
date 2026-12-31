# 3832 - any/all tests ignore mapping operands instead of iterating keys

- Issue: https://github.com/weirdbricks/krikri/issues/3832
- Class: test-semantics parity (audit sweep of `src/krikri/krikri_jinja_filters.cr`, no role)

## What diverged

Ansible registers Python's builtin `any`/`all` directly as test plugins
(`plugins/test/core.py`'s `'any': any, 'all': all`), and Python iterates a
dict over its KEYS, so `{'a': false} is any` tests the truthiness of the key
`'a'` - a non-empty string, hence truthy - and answers True:

- real 2.21.6: `{{ {'a': false} is any }} {{ {'a': false} is all }}` ->
  `True True`
- krikri:      the shared `any_all_items` helper coerced every non-array
  operand to `[]`, so `any?` answered False and `all?` True from the empty
  collection -> `False True`.

## The fix

`any_all_items` (the #3834 fix spot) now returns the mapping's keys when the
operand is a hash, before the non-iterable TypeError ladder; arrays keep
their elements and non-iterables keep #3834's raises. String operands are
sibling issue #3833's lane and are deliberately untouched here. The empty
mapping keeps the empty-collection verdict for free (`any({})` is False,
`all({})` is True in Python too), and a falsy key (`''`) is falsy under the
same `py_truthy` the array path uses.

## Fixture

The issue's minimal playbook verbatim: a `debug` msg of
`{{ {'a': false} is any }} {{ {'a': false} is all }}`. `expected.out` was
captured with `bin/krikri-capture-case` from real ansible-core 2.21.6
(env.txt drops this box's CryptographyDeprecationWarning capture noise); the
task succeeds (rc=0), so no exit_code.txt is recorded.