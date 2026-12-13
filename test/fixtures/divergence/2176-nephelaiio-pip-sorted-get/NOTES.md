# #2176 - nephelaiio.pip: unknown filter in a task's `vars:` block

- Issue: https://github.com/weirdbricks/krikri/issues/2176
- Role: `nephelaiio.pip` (ubuntu, round round29935974 /
  `logs___1796155082`, cold and warm)
- Class: output gap - the failed task's error block differs from
  ansible's.

**What diverged.** The role's first task sets `_pip_packages` from a
task-level `vars:` entry that calls the collection filter
`nephelaiio.plugins.sorted_get`, which the round's controller did not
have installed. Real ansible reports the whole finalization chain - the
task, the module, the arg `_pip_packages`, and finally the compile
failure of the entry that defines `_pip_packages_default`, its innermost
Origin at that definition's value token:

```
[ERROR]: Task failed: Finalization of task args for 'ansible.builtin.set_fact' failed: Error while resolving value for '_pip_packages': Syntax error in template: No filter named 'nephelaiio.plugins.sorted_get'.
```

with `fatal: ... {"changed": false, "msg": "Task failed: Finalization of
task args for ..."}`. krikri printed the bare `No filter named '...'.`
(and before 0.9.83x it crashed the whole process on it).

**Fix.** `render_task_vars` rendered every task-level `vars:` entry
eagerly and re-raised an unknown filter name out of that render. But a
task-level `vars:` value is compiled by ansible-core only at the render
that CONSUMES it, so the failure belongs to that use site: krikri now
keeps the entry's raw text (the same keep-it-lazy treatment a raising
known filter already got) and the consuming arg's finalization raises it
again, already wrapped by `resolving_value_error` and chained by
`chain_value_failure_stanza` into real's block. Two behaviours follow
from real's own semantics and are pinned in
`test/integration/unknown_filter_task_vars_test.cr`: an entry nothing
consumes never fails anything (live-verified vs 2.21.6), and the loop
paths get the same treatment per item instead of dropping the entry.

**Fixture.** The role's `tasks/main.yml` first task verbatim (the round
died there, so the later apt/yum tasks are not copied - they would also
write to the machine), the role's `defaults/main.yml` verbatim, and a
play that runs the role against localhost with facts gathered as the
round's ansible did. `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6 (this repo's
parity target).
