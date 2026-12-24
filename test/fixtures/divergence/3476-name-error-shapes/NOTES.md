# #3476 - templated task-name error shapes that already match real

- Issue: https://github.com/weirdbricks/krikri/issues/3476
- Found by: the code-quality audit of `src/krikri/task_executor/executor_display_misc.cr`.

This case pins the name-marker shapes the rescue sites in
`executor_display_misc.cr` serve today, so their narrowing and comments cannot
change them: undefined variables (bare, in a condition, nested in a variable
value, dotted, inside a multi-part value), attribute and key misses, a type
error, loop variables (`item` undefined in a name, loop-attribute misses),
mixed good and bad spans, `lookup('vars', ...)` misses, `int` and `default()`
filters, an include_role task name rendering its own error, and a plain task
name.

Shapes that do NOT match real yet (block tags in names, unknown filters and
syntax errors, a failure inside a conditional, list-literal spans) are left out
on purpose; see #3476 and `3476-filter-failure-name-wording` for the filter
failures that do.

`expected.out` was captured from real ansible-core 2.21.6 via
`bin/krikri-capture-case`.
