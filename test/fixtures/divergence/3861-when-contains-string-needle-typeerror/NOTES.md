# 3861 - hand-rolled ConditionalEvaluator 'is contains' stringifies the needle instead of raising TypeError

- Issue: https://github.com/weirdbricks/krikri/issues/3861
- Source: split from #3826 (the engine-side contains String-branch fix, landed
  0.9.4445); no role
- Class: test-plugin error parity (tier-1 behaviour)

Real ansible-core 2.21.6 evaluates a bare `when:` conditional through the test
plugin, whose `contains` is Python's `value in seq` (plugins/test/mathstuff.py):
against a string haystack Python's `in` requires a string as its left operand,
so a non-string needle raises the builtin's TypeError, which becomes the test
plugin's failure:

- real 2.21.6: task fails with `A 'when' expression failed: The test plugin
  'ansible.builtin.contains' failed: 'in <string>' requires string as left
  operand, not int`
- krikri:      the hand-rolled evaluator's String branch stringified the needle
  (`right.try(&.as_s?) || right.to_s`) and answered from the substring search -
  the bare literal needle resolves to no value through the resolver, so the
  empty string made `'abc' is contains(1)` come back TRUE and the task ran.

The fix mirrors #3826: the String branch raises the builtin's own TypeError
wording as a TestPluginError for every non-string needle (int, bool, float,
NoneType, list, dict - the lazy-container class names real reports - and the
bigint-sentinel wire form of a too-wide integer, which is an int). Bare literal
needles resolve to no value through the hand-rolled resolver, so the literal's
own spelling names the type; the unit test in
`test/unit/conditional_evaluator_test.cr` pins the set live-verified against
ansible-core 2.21.6.

## Fixture

The issue's minimal bare `when:` conditional (the engine path's twin #3826 case
pins the `{{ }}` form): `when: "'abc' is contains(1)"` fails the task at
conditional-evaluation time.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 (env.txt drops this box's CryptographyDeprecationWarning
capture noise); the tool's `exit_code.txt` pins real's rc=2 for the failed
task, which the replay asserts alongside the transcript.