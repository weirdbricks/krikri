# #2295 - a reserved register name inside a when:-false block never warns

- Issue: https://github.com/weirdbricks/krikri/issues/2295
- Role: `derjd.icinga2downtime` (rocky host, round `logs___1796333957`, round29938914)
- Class: output gap (missing reserved-name warning for a skipped block's child)

**What diverged.** `tasks/main.yaml` opens with a `when: i2d_add == "yes"`
block whose first task is `register: now` - `now` is one of ansible-core's
reserved names (a Jinja environment global, see `vars/reserved.py`). The
role's own default is `i2d_add: 'no'`, so on the round host the block's
conditional was False and every child only printed `skipping:`. Real still
warns, because its strategy reaches each child (its own
`VariableManager.get_vars` runs, then the inherited conditional evaluates
False) and the register name is applied to the variable manager - so
ansible-core 2.21.6 ends its transcript with

```
[WARNING]: Found variable using reserved name 'now'.
Origin: <WORK>/roles/derjd.icinga2downtime/tasks/main.yaml:9:17
...
```

krikri printed the same six skip lines and nothing else (200 B vs 427 B in
the round's `compare_cold.diff`), because a fully-skipped block's children are
printed by `print_skipped_tasks`, which never went through `run_task_batch`'s
own pending-warning flush - so the warning the parser had parked on the child
Task object was simply dropped.

**Fixture.** The role's `tasks/main.yaml` and `defaults/main.yaml` are copied
verbatim (nothing executes: both blocks are gated on the role's own
`i2d_add: 'no'`/`i2d_remove: 'no'` defaults, so no request ever reaches an
icinga API and no host state is touched). The play is the round's `site.yml`
adapted to localhost with `gather_facts: false`, and `inventory.ini` pins the
interpreter so real's discovery warning stays out of the transcript.

**Fix.** `print_skipped_tasks` now flushes each skipped child's pending
reserved-name warning, which is where real reaches that child too.
