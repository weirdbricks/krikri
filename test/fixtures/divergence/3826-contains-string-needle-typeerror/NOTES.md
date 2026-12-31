# 3826 - contains returns false instead of raising on a string/int needle mismatch

- Issue: https://github.com/weirdbricks/krikri/issues/3826
- Source: audit sweep of src/krikri/krikri_jinja_filters.cr (split from #3658); no role
- Class: test-plugin error parity (tier-1 behaviour)

Real ansible's `contains` test is Python's `item in value`: against a string
value Python's `in` requires a string as its left operand, so a non-string
needle raises the builtin's TypeError, which becomes the test plugin's
failure:

- real 2.21.6: task fails with `The test plugin 'ansible.builtin.contains'
  failed: 'in <string>' requires string as left operand, not int`
- krikri:      `msg: false` - the test stringified the needle
  (`raw.includes?(py_str(item))`) and answered False from the substring
  search.

The fix raises the builtin's own TypeError wording for every non-string
needle against a string value (int, bool, float, NoneType, list, dict - the
lazy-container class names real reports - and the bigint-sentinel wire form
of a too-wide integer, which is an int, not a string). The int/NoneType/
bool/float/list/dict/bigint variants are pinned by the unit test in
`test/unit/krikri_jinja_filters_test.cr`.

The sibling `contains` aspects stay in their own issues: non-iterable
values (#3827) and native dict-key membership (#3825, already fixed).

## Fixture

The issue's minimal playbook (adapted to pin the interpreter like the other
test-plugin error cases): `{{ 'abc' is contains(1) }}` in a `debug` msg
fails the task at argument-finalization time.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 (env.txt drops this box's CryptographyDeprecationWarning
capture noise); the tool's `exit_code.txt` pins real's rc=2 for the failed
task, which the replay asserts alongside the transcript.