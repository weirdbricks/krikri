# 3806 - subelements accepts a nonexistent subfields keyword argument

- Issue: https://github.com/weirdbricks/krikri/issues/3806
- Class: filter argument-binding parity (audit sweep of `src/krikri/krikri_jinja_filters.cr`, no role)

## What diverged

Real ansible-core registers core.py's `subelements(obj, subelements,
skip_missing=False)` and calls it through CPython, so the argument binding
refuses a keyword the signature does not have before the body runs:

- real 2.21.6: task fails with `The filter plugin
  'ansible.builtin.subelements' failed: subelements() got an unexpected
  keyword argument 'subfields'`
- krikri:      the filter read `kwargs["subfields"]` as a field-spec alias
  (and ignored it whenever a positional was present), so the same template
  instead failed deeper with `the key 'a' should point to a list, got 1`.

The fix drops the alias and mirrors CPython's binding refusals inside the
plugin wrapper: unknown keywords (`subelements() got an unexpected keyword
argument '<name>'`), a keyword `obj`/`subelements`/`skip_missing` colliding
with a positional (`got multiple values for argument '<name>'` - the piped
value fills `obj`, so `obj=` can never be a field alias), and excess
positionals (`takes from 2 to 3 positional arguments but 4 were given`).
Keyword errors are raised in call order and win over the excess-positional
error, matching CPython 3.13's binding. The collision and excess-positional
wordings are pinned by the unit tests in
`test/unit/filter_batch2_test.cr`'s subelements describe; the sibling #3807
(field-vs-obj validation order) is a separate fix.

## Fixture

The issue's minimal playbook, adapted to the corpus conventions (named task,
`connection: local`): `{{ [{'a': 1}] | subelements('a', subfields=1) }}` in a
`debug` msg fails the task at argument-finalization time.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 (env.txt drops this box's CryptographyDeprecationWarning
capture noise); the tool's `exit_code.txt` pins real's rc=2 for the failed
task, which the replay asserts alongside the transcript.