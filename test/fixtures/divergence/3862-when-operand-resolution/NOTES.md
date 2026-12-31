# 3862 - bare when: with literal and undefined operands

- Issue: https://github.com/weirdbricks/krikri/issues/3862
- Class: hand-rolled ConditionalEvaluator operand resolution (split from the
  #3829 fix report; no role)

## What diverged

A bare `when:` condition goes through the hand-rolled
`ConditionalEvaluator`, whose `is subset/superset/contains` family resolves
operands with `resolve_test_operand`. Two operand shapes diverged (both
live-verified against ansible-core 2.21.6):

1. **Literal scalar operands** - `when: 5 is subset([1])`: the resolver read
   the literal `5` as a variable name → nil → the empty-collection coercion
   answered from `[]` (task ran; `is superset` skipped), where real evaluates
   the literal and fails the task with the test plugin's TypeError wording
   (`The test plugin 'ansible.builtin.subset' failed: 'int' object is not
   iterable`, under the test name the condition wrote). Container literals
   (`[1] is subset([2])`, `{'a': 1} is superset(...)`) and the `none`/`true`/
   float/bigint literals diverged the same way. The `{{ }}` engine path
   handled literals correctly (#3829); the gap was the hand-rolled resolver.

2. **Undefined operands** - `when: no_such_var is superset([1])` and the
   engine-path twins (`msg: "{{ no_such_var is subset([1]) }}"`,
   `{{ no_such_var is any }}`): the lenient undefined marker converted to
   JSON null at the engine's JSON-test boundary, so the test answered from
   NoneType (`'NoneType' object is not iterable` where real reports
   `'no_such_var' is undefined`); the hand-rolled side's nil coercion made a
   bare `when:` answer vacuously True under lenient callers. Real fails every
   test applied to an undefined value (defined/undefined excepted) with the
   undefined wording.

## The fix

- `ConditionalEvaluator.resolve_test_operand` now evaluates a literal operand
  (the existing `literal_operand?` family) through the engine's structured
  evaluation, so the test receives the literal's VALUE and #3829's
  non-iterable TypeError (or the container's real verdict) follows.
- A new `resolve_test_operand_or_undefined` - used by the
  subset/superset/contains handler - fails a bare-name operand no var
  resolves with `'#{name}' is undefined`, tested value first (real's
  `set(a) <= set(b)` evaluates a before b).
- `KrikriJinjaFilters.register_json_test` converts a test's value/arguments
  through `jsonify_test_operand`, which raises the engine's undefined error
  for an undefined marker instead of converting it to JSON null.

Sibling issues kept separate: #3861 (the `is contains` needle stringification)
and #3863 (the `_AnsibleTaggedInt`/`_AnsibleTaggedFloat` datatag naming for
variable-sourced operands - a literal operand's plain `int`/`float` wording is
correct and pinned here).

## Fixture

The issue's minimal repro: two bare `when:` conditions - a literal scalar
against `is subset` and an undefined name against `is superset` - with
`ignore_errors` so one transcript pins both gaps (real exits 0 once both are
ignored; `exit_code.txt` pins it).

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 (env.txt drops this box's CryptographyDeprecationWarning
capture noise).