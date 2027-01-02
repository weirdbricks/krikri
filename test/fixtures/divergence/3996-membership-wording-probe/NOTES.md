# 3996 - membership error-wording probe re-runs side-effecting lookups

- Issue: https://github.com/weirdbricks/krikri/issues/3996

**What diverged.** The membership TypeError wording recovery re-evaluated
both `in`/`not in` operands through the engine after the failed evaluation,
without replaying the lookups that evaluation had already recorded. A
`lookup('pipe', ...)` operand therefore ran twice, where real ansible-core
2.21.6 templates the condition once.

## What this case pins

The counter file the pipe lookup appends to is read back with a `file` lookup
in a later debug task, so the transcript records the execution count. Real's
transcript shows `1` and the failing clause carries the
`argument of type 'int' is not iterable` wording.

## Fix

The wording recovery replays the lookups recorded since a mark taken before
the failed evaluation, so recovering the operand types does not run the side
effect again.
