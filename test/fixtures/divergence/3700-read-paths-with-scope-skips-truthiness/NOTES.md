# Issue #3700

https://github.com/weirdbricks/krikri/issues/3700

`ExpressionReadPaths.with_scope` skipped boolean, ternary and comparison
expressions, so `d and flag` had no read scope and krikri eagerly rendered
every member of the lazy container `d`, running the member's side-effecting
lookup. Real ansible-core 2.21.6 evaluates the container's truthiness by
length without rendering its members.

The member's `lookup('pipe', ...)` command exits non-zero so the unrendered
lookup is observable in the transcript: real ansible succeeds with
`False literal`, while eager rendering would fail the task inside the
member's lookup.
