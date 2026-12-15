# #2895 - an unresolvable module name must abort the parse

- Issue: https://github.com/weirdbricks/krikri/issues/2895
- Modules: `bogus_module_xyz` (none resolves)
- Class: behaviour (playbook-load refusal vs per-task skip)

**What diverged.** `ansible-playbook` resolves each task's action while
loading the playbook (`Task.load` -> `ModuleArgsParser`) and aborts the whole
run for a name nothing resolves: rc=4, no PLAY output at all, the
`[ERROR]: couldn't resolve module/action '<name>'.` line plus the task's
Origin block. krikri deferred name resolution to execution, so a task naming
a nonexistent module skipped (or ran the `uses unimplemented plugin` path)
and the rest of the play executed, with the run only failing at its end.

**Why.** The parse-time refusal only covered tombstoned-removed names and a
handful of specific redirect shapes; every other `reference_resolves?`
verdict of `false` was left to the executor's unavailable-module flow. The
parser now refuses the load for any name the baked tables prove cannot
resolve, keeping the escapes real's loader has (the role/playbook `library/`
source, an external module plugin, the playbook-adjacent `collections/`
tree) and the lazy shape of `action:`/`local_action:` directives.
`ansible.builtin.`/`ansible.legacy.` spellings became decidable against
ansible-core's own baked name set, which is what the FQCN typo in the issue
(`ansible.builtin.setupp`) needed.

**Fixture.** The issue's own repro (no role involved); `expected.out` was
captured from real ansible-core 2.21.6 with `bin/krikri-capture-case`.
