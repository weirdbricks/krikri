# 3957 - comparison re-type probe re-runs side-effecting lookups

- Issue: https://github.com/weirdbricks/krikri/issues/3957

## What diverged

`ComparisonEvaluator#evaluate_simple_value_typed` resolved a numeric-looking
comparison operand through the hand-rolled evaluator and then probed the
structured (Jinja engine) path to recover its real type, without a
side-effect guard. The expression was also re-evaluated by the engine-first
comparison fallback and by `native_typed_value`'s plain-substitution fallback
after an engine failure. A `lookup('pipe', ...)` operand therefore ran four
times, where real ansible-core templates the expression once.

## What this case pins

The counter file the pipe lookup appends to is read back with a `file` lookup
in a later debug task, so the transcript records the execution count. Real's
transcript shows `1`, and the failing comparison carries the engine's
`'<' not supported between instances of 'str' and 'int'` wording.

## Fix

The structured re-type probe is skipped for a side-effecting operand: the
operand is evaluated structured once instead. A side-effecting expression
whose engine render fails now propagates that failure rather than falling
back to a second evaluation in the comparison and native-typed param paths.
