# #2894 - a skipped `include_tasks:` loses its result payload at `-v`

- Issue: https://github.com/weirdbricks/krikri/issues/2894
- Modules: `ansible.builtin.include_tasks`
- Class: structured output (`-v` skip dump)

**What diverged.** ansible-core's default callback dumps the skipped result
for ANY task at verbosity > 0 (`_run_is_verbose` -> `_dump_results`), so a
when:-skipped `include_tasks:` prints the cleaned skip result - changed,
false_condition, skip_reason - and its all-skipped aggregate the
`All items skipped` msg. krikri printed a bare `skipping: [host]` line for
the solo include and the aggregate, and a debug-shaped
`{"false_condition": false}` for a loop item, because the include display
sites built their own suffix instead of taking the module-keyed skip dump
that the general task path already uses.

**Why.** The include-family skip sites now route through the same
`skipped_line_suffix_for`/`skip_line_suffix_all_skipped` helpers as every
other task, so an include's -v line carries real's cleaned result (with its
loop bindings, loop_control's `index_var` pair included). The handler flush
takes the same rule - a skipped include handler's lines dump the same shape.

**Fixture.** The reporter's own playbook and include, adapted only to run
against localhost; `expected.out` was captured from real ansible-core 2.21.6
with `bin/krikri-capture-case`.
