# #3958 - bracket lookup fallback re-runs side-effecting q()/lookup calls

- Issue: https://github.com/weirdbricks/krikri/issues/3958

**What diverged.** The native typed structured pass evaluated the whole
`msg` expression (running the `q('pipe', ...)` side effect once) and then
failed on the trailing `missing_var`; the plain-substitution fallback
evaluated the expression again, running `q()` a second time where real
ansible-core 2.21.6 templates the task arg once.

## What this case pins

The failing task's transcript and the side-effect count: the counter file
still holds one byte, so the final `lookup('file', ...) | length` is `1`.

## Fix

`native_typed_value` no longer falls back to plain substitution after its
structured evaluation failed when the span carries a side-effecting
`lookup`/`query`/`q` or custom filter call; the structured failure is
surfaced instead.
