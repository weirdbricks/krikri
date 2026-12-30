# 3703 - comparison evaluator NaN ordering comparisons return true instead of false

Issue: https://github.com/weirdbricks/krikri/issues/3703

## What diverged

Python/Jinja ordering comparisons with a NaN operand are all False because NaN
is unordered, not equal. krikri mapped NaN to comparison result `0`, so both
`<=` and `>=` against a NaN answered True. The template path delegates
comparisons to the krikri-jinja engine, whose `compare_values` has the same
total-order mapping; both it and the hand-rolled evaluators now treat a NaN
operand as unordered.

## Cause

`compare_values` in `comparison_evaluator.cr`, its twin in
`conditional_evaluator.cr`, and krikri-jinja's `compare_values` encoded NaN as
equal (0). Ordering now returns a nil/unordered marker that every ordering
operator answers False for.
