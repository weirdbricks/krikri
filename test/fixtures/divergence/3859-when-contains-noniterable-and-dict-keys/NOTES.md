# 3859 - hand-rolled ConditionalEvaluator 'is contains' answers false instead of Python in-semantics

- Issue: https://github.com/weirdbricks/krikri/issues/3859
- Source: audit sweep of src/krikri/conditional_evaluator.cr (kind: conditional);
  split from the #3827 discovery
- Class: tier-1 behaviour (test-plugin error parity and test verdicts)

Real ansible-core 2.21.6 evaluates a bare `when:` conditional through the test
plugin, whose `contains` is Python's `value in seq` (plugins/test/mathstuff.py).
The hand-rolled ConditionalEvaluator's contains branch diverged in two ways
(the string-needle facet was already fixed by #3861):

- A non-iterable haystack (int/float/bool/NoneType, literal or variable) raises
  `argument of type '<type>' is not iterable` as the test-plugin failure, with
  YAML-loaded variable scalars naming their ansible datatag class
  (`_AnsibleTaggedInt`/`_AnsibleTaggedFloat`); krikri fell through to false
  and skipped the task.
- Mapping membership matches keys natively, so `d: {1: 'x'}` with
  `d is contains(1)` is True (the engine-side twin is #3825); krikri asked
  `has_key?(str(needle))` and answered false.

The fix mirrors the engine registration: non-iterables raise the Python
TypeError wording through PluginFailure, dict membership reuses the native
key-candidate lookup, and the literal operand resolution from #3862 supplies
the literal VALUE for a clause scalar.

## Fixture

The issue's minimal playbook: a literal int haystack, a variable dict with an
int key, and the already-fixed string haystack with an int needle.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 (`env.txt` drops this box's CryptographyDeprecationWarning
capture noise).
