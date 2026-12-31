# 3860 - contains: missing-needle call skips Python's arity error

- Issue: https://github.com/weirdbricks/krikri/issues/3860
- Source: audit sweep of src/krikri/krikri_jinja_filters.cr (split from #3658); no role
- Class: test-plugin error parity (tier-1 behaviour)

Real ansible's `contains` test is `def contains(seq, value): return value in
seq` (ansible/plugins/test/mathstuff.py), so a call without the needle fails
on Python's arity check before the body - and before any container TypeError -
runs:

- real 2.21.6: task fails with `The test plugin 'ansible.builtin.contains'
  failed: contains() missing 1 required positional argument: 'value'`
- krikri:      `{{ 5 is contains() }}` raised the #3827 non-iterable wording
  (`argument of type 'int' is not iterable`) and `{{ [1] is contains() }}`
  answered false.

The fix rejects a call with no needle argument before the container-shape
dispatch, for every container shape. An explicit `none` needle is still an
argument and keeps its normal membership verdict.

The sibling `contains` aspects stay in their own issues: non-iterable
values (#3827), String-branch needle TypeError wording (#3826) and native
dict-key membership (#3825, already fixed).

## Fixture

The issue's minimal playbook: two `debug` tasks, `{{ 5 is contains() }}`
and `{{ [1] is contains() }}`, both with `ignore_errors: true` so the
transcript pins both failures and the recap.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 (env.txt drops this box's CryptographyDeprecationWarning
capture noise); both tasks ignore their failure, so real exits 0 and no
exit_code.txt is needed.
