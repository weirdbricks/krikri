# #2703 - a python `library/` module gets no interpreter-discovery fact or warning

- Issue: https://github.com/weirdbricks/krikri/issues/2703
- Class: output gap - a playbook-local python module's result lacks the
  discovered-interpreter fact and its warning

## What diverged

On an unpinned interpreter, real ansible-core resolves the module's python
interpreter for EVERY module it runs, including a `library/<name>.py` module
(a playbook's or role's own python module) and a collection python module.
The first such run therefore carries `ansible_facts.discovered_interpreter_python`
plus the "Host ... is using the discovered Python interpreter ..." warning,
and commits the fact for the rest of the run. krikri ran the module but
skipped the discovery stamping entirely, so a library module task registered
`['changed', 'failed', 'warnings', 'msg']` where real registered
`['changed', 'failed', 'warnings', 'ansible_facts', 'msg']`, and the
discovery `[WARNING] ... See https://...` line never printed.

## Root cause

`interpreter_discovery_applies?` in
`src/krikri/task_executor/executor_facts_register.cr` returned false for
`task.unavailable_module` - the flag krikri sets on every module it has no
plugin for, which is also how a `library/` python module (and the import
gate standing in for an unported collection module) is dispatched. Those
paths DO run a real module on the target through `stamp_interpreter_discovery`,
so the blanket exclusion silenced the stamp. The surrounding deliberate
exemptions are real: `raw`/`script` (no module payload), `debug`/`assert`/
`fail`/`pause`/`set_fact`/`set_stats`/`group_by`/`add_host` (controller-side
actions), and `setup`/`gather_facts` (the gatherer stamps its own facts).

## Fixture

Play 1 is the issue's repro: a playbook-local `library/probelib.py` module on
an unpinned interpreter, a debug dump of its keys/warnings/facts, then a
builtin `command` proving the discovery was committed (that result carries
neither the fact nor the warning). Play 2 loops the same module: only the
first contact of the run discovers, so neither item re-stamps and the loop
aggregate has no `ansible_facts`.

`expected.out` is real ansible-playbook 2.21.6's transcript, captured through
`bin/krikri-capture-case`, never krikri's output.
