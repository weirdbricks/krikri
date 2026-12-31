# #3715 - variable_lookup bare rescues swallow computed-index evaluation failures

- Issue: https://github.com/weirdbricks/krikri/issues/3715

**What diverged.** `resolve_expression_index_key` and
`evaluate_computed_index` wrapped engine evaluation in a bare `rescue nil`,
so a failed index expression (division by zero, a raising filter/test
plugin, a recursion cycle) became a literal-key miss and the `is defined`
test answered false while real ansible failed the task. `expected.out` is
real ansible-core 2.21.6.

**Fixture.** Both failing shapes from the issue: a computed index that
divides by zero under `is defined`, and an index expression whose filter
plugin raises. `ignore_errors: true` lets both tasks run so the recording
pins both failure messages.
