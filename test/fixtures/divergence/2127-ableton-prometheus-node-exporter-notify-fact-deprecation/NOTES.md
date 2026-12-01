# 2127 - ableton.prometheus_node_exporter: missing fact deprecation Origin for a templated notify

- Issue: https://github.com/weirdbricks/krikri/issues/2127
- Role: `ableton.prometheus_node_exporter` (ubuntu), round `logs___1796086053`
- Evidence: `logs___1796086053/ableton_prometheus_node_exporter/compare_cold.diff` (block 29)

## What diverged

Inside the role's `tasks/debian/install-package-apt.yml`, the notifying copy
task templates a top-level fact in its `notify:`:

```yaml
  notify: "Restart node_exporter for {{ ansible_service_mgr }}"
```

Real ansible post-validates a task's whole `notify:` list as part of running
the task, so that fact read prints the INJECT_FACTS_AS_VARS deprecation block,
Origin'd at the notify value token and followed by its excerpt. krikri printed
no block at all for it (the neighbouring blocks from the role's `when:` clauses
were emitted), so the PLAY RECAP block was short by one warning.

krikri rendered the notify value with no templating site registered, so the
fact read had no placeable Origin and the emission was dropped
(`VarSubstitutor.fact_read_origin` returns nil unless a template file, when:
site, loop source or task param site names the read). `notify:` is a task
keyword whose value real post-validates inside the task, exactly like the
already-registered keyword sites, so `TaskExecutor#notify_handlers` now
registers the `notify` keyword as the render site for the list.

Real templates the whole list in ONE operation (live-verified against 2.21.6:
a two-entry list whose entries both read facts prints ONE block, at the first
entry's own scalar), which the registration keeps: one site for the list, and
the Origin falls back to the item that named the fact.

Real raises that render from the task's own post-validation - after the
conditional, before the module runs - so the block also appears for a task
whose result turns out unchanged (or failed) and whose handler is never
fired. krikri only rendered the list on the changed result that dispatches
it, so a warm rerun (the round's warm phase) lost the block again; the render
now happens in the two execution funnels (`execute_task_once`,
`prepare_batch_step`) and the notifying dispatch reuses its result.

## Case

`playbook.yml` runs the role; `roles/ableton.prometheus_node_exporter/tasks/
debian/install-package-apt.yml` is the role's file with the notifying copy
task verbatim and the `apt:` install left out (a real-host package step the
in-process corpus cannot run). The role's `tasks/main.yml` includes it, and
its `handlers/main.yml` holds the handler the notify renders to on this box.
The play's `pre_tasks:` seed the copy's destination first, so the role's task
reports `ok` and notifies nothing - the warm-run shape whose block used to be
missing. The copy writes into the case's own scratch tree via
`{{ playbook_dir }}`, and `become: false` replaces the role's `become: true`
so the replay needs no privilege escalation. `expected.out` is
`bin/krikri-capture-case`'s capture from ansible-core 2.21.6.
