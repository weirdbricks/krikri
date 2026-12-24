# #3310 - ternary else-arm env lookup loses its strict-conditional origin

- Issue: https://github.com/weirdbricks/krikri/issues/3310
- Class: behaviour - strict-conditional error lineage for a ternary
  walked the test expression instead of the chosen else arm

**What diverged.** `ConditionalEvaluator.strict_boolean_lineage_origin`
splits a ternary into test / then-arm / else-arm, evaluates the test,
then recurses into the chosen branch. On the false-test path it picked
`else_parts[0]` (the test itself, again) instead of `else_parts[1]`
(the else arm), so a `lookup('env', ...)` in the else arm never
contributed its `at "<environment variable '...'>"` origin clause and
the error dropped the clause real ansible prints.

**Fix.** Pick `else_parts[1]` on the false-test path, matching the
sibling ternary walks in this file which already use `else_parts[1]`.

`expected.out` is captured from real ansible-core 2.21.6 by
`bin/krikri-capture-case` (never from krikri's own output).
