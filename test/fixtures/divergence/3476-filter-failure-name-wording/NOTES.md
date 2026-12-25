# #3476 - filter-plugin and lookup failures in templated task names

- Issue: https://github.com/weirdbricks/krikri/issues/3476
- Found by: the code-quality audit of `src/krikri/task_executor/executor_display_misc.cr`
  (the bare `rescue e` arm of `render_complex_name_span`).

**What diverged.** A span whose failure is a filter plugin's own error
(`from_json`, `b64decode`, `regex_replace`, `first` on an empty list) or a
lookup's own error (`lookup('file', ...)`) was banner-rendered as
`<< error N - Error rendering template: <msg> >>` and always truncated the
rest of the name. Real 2.21.6 shows the bare message, and truncates only when
the span combines operands with a binary operator (`== 1`, `~`) - a later
`{{ nope }}` in the same name still reports its own error.

Cases in this directory: a lone filter failure, a failure followed by a later
undefined span, a lookup failure followed by one, an empty `first`, a filter
chain, a comparison (truncates), a `default()` after the failure (does not
catch it, the later span still reports), `b64decode` and `regex_replace`.

Not covered here (still divergent, tracked in #3476): unknown filters and
syntax errors (real collapses the whole name to the single marker), a failure
inside an inline conditional (real truncates only when it sits in the
condition), list-literal spans, and block tags in names.

`expected.out` was captured from real ansible-core 2.21.6 via
`bin/krikri-capture-case`.
