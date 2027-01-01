# Issue #3902

https://github.com/weirdbricks/krikri/issues/3902

`ExpressionReadPaths.with_scope` only recognized boolean, ternary and
comparison operators when written with spaces around the keyword, so
parenthesized spellings like `not(d)` and `1 in(d)` bypassed the lazy-narrowing
gate and rendered every member of the lazy container `d`. Real ansible-core
2.21.6 evaluates the container's structure only (`not(d)` -> false,
`1 in(d)` -> true) and never runs the member's lookup.

The member's `lookup('pipe', ...)` command exits non-zero so the unrendered
lookup is observable in the transcript: real ansible succeeds with
`false`/`true`, while eager rendering fails the task inside the member's lookup.
