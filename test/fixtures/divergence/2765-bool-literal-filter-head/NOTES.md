# #2765 - a literal boolean filter head became null on the task-argument path

- Issue: https://github.com/weirdbricks/krikri/issues/2765

**What diverged.** `{{ true | human_to_bytes }}` and `{{ true | split }}` in a
task argument reached the hand-rolled filter dispatch with the head resolved as
JSON null: the bare `true` literal was treated as a variable NAME (always
undefined) instead of Jinja2's boolean literal. `human_to_bytes` then reported
`can't interpret following string: None` where real says `...: True`, and
`split` blamed a `'NoneType'` where real names a `'bool'`. A boolean held in a
variable (`b: true`, `{{ b | ... }}`) and the same literal inside a `.j2`
template were both already correct, which pinned the bug to the
task-argument evaluator's literal handling rather than any one filter.

**Fixture.** Both failing literal chains plus the variable-held boolean that
was already correct, and `type_debug`/`string` to show the head resolves to a
real bool. `expected.out` is real ansible-core 2.21.6.
