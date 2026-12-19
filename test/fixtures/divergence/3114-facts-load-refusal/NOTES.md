# 3114 - `facts:` must refuse the load; ansible-core 2.21.6 ships no facts module

- Issue: https://github.com/weirdbricks/krikri/issues/3114
- Class: tier-1 behaviour (whole-run load refusal vs a task that runs)

**What diverged.** A `facts:` task (even behind `when: false`) made real
ansible-core 2.21.6 refuse the whole run at playbook load - rc=4, no PLAY
output, the `[ERROR]: couldn't resolve module/action 'facts'.` line plus the
task's Origin - while krikri resolved `facts` to its own plugin and ran the
task (the play completed, rc=0). Same for the `ansible.builtin.facts` and
`ansible.legacy.facts` spellings.

**Why.** `plugins/facts.cr` is the gather engine's own fact-collection
module, uploaded and dispatched directly by plugin_manager's
facts-gathering path (`plugins.add("facts") if play.gather_facts?`); it is
not a module ansible-core exposes to playbooks. The pinned 2.21.6 ships no
`facts` module file, no action plugin and no routing entry
(ansible_builtin_runtime.yml carries none for it - verified in the
installed 2.21.6 and by `ansible-doc yum`-style probes), so a task naming
it is one of the names the loader cannot place and the load refusal of
issue #2895 applies. The registry entry this case replaces was added only
because the registry cross-check demanded one entry per plugin binary, on
the premise "Ansible treats facts as setup's alias" - stale since 2.21
removed the internal facts module. The fix drops the task-name
registration (the binary stays, with its own direct-invocation specs in
test/integration/facts_test.cr) so the existing unresolvable-name refusal
answers, keeping the escapes real's loader has: a role/playbook
`library/facts.py` still shadows and runs (PythonModuleRunner), and an
explicit `gather_facts:` task and the implicit gathering keep working
through the `ansible.builtin.gather_facts`/`setup` spellings.

**Fixture.** Minimal repro (no role involved); `expected.out` is
`bin/krikri-capture-case`'s capture from real ansible-core 2.21.6.
