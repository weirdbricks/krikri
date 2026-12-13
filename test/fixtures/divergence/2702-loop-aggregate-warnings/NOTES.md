# #2702 - a loop's aggregate registered result drops the per-item warnings real unions into it

- Issue: https://github.com/weirdbricks/krikri/issues/2702
- Class: output gap - a looped task's registered aggregate is missing its
  `warnings` key

## What diverged

Real's loop aggregate (`UnifiedTaskResult` built by
`_internal/_task.py`'s `build_loop_result`) extends the aggregate's
`warnings` from every item's own list, exactly as it extends `deprecations`;
krikri unioned only the deprecations. So a two-item `command` loop
registered `['changed', 'failed', 'msg', 'results']` where real registered
`['changed', 'failed', 'warnings', 'msg', 'results']`, and
`r.warnings | default('NONE')` answered `NONE` against real's list carrying
item 1's interpreter-discovery warning. The per-item entries already carried
their own `warnings` in both engines - only the aggregate was short.

## Root cause

`finish_looped_task`'s aggregate builder in
`src/krikri/task_executor/executor_loops.cr` unioned each `results[]`
entry's `deprecations` but never its `warnings`, so the aggregate export
(`ResultShape.normalize_registered!` places `warnings` between `failed` and
`deprecations`) had no `warnings` key at all.

## Fixture

Play 1 is the issue's repro verbatim: a two-item `command` loop whose item 1
carries the interpreter-discovery warning, followed by a debug dump of the
aggregate's keys and warnings. Play 2 pins the interpreter (no discovery
output, so the case is deterministic) and runs a two-item loop of a library
module that warns on every run: real extends the aggregate without
deduping, so the aggregate carries the same text once per item while the
callback's Display dedupe prints one `[WARNING]` line.

`expected.out` is real ansible-playbook 2.21.6's transcript, captured through
`bin/krikri-capture-case`, never krikri's output.
