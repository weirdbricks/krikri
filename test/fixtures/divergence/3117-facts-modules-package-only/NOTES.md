# 3117 - FACTS_MODULES multi-module dispatch: a non-setup entry alone

- Issue: https://github.com/weirdbricks/krikri/issues/3117
- Modules: `gather_facts` action + `package_facts`
- Class: tier-1 behaviour (which facts a gather collects)

## What diverged

`ansible_facts_modules: [package_facts]` on a play with `gather_facts: true`
makes real `ansible-playbook` 2.21.6 gather ONLY `packages` - the action
dispatches every FACTS_MODULES entry, and that list has no setup in it. The
registered `ansible_facts` keys are exactly `["_ansible_facts_gathered",
"packages"]`: `packages is defined` reads true, `hostname is defined` reads
false. krikri resolved the list (92a9028ce) but then discarded it and always
ran its native setup body, so it gathered the full setup fact set and no
packages at all - a complete inversion of real's result.

## Why

`plugins/action/gather_facts.py`'s `run()` iterates the resolved
FACTS_MODULES list and runs each entry as its own module, merging the
results (`_combine_task_result`); the setup body is one possible entry, not
the gather. krikri's two callers (the implicit Gathering Facts task and the
explicit `gather_facts:` action path) bound the resolved list to `_` and
dispatched the facts plugin unconditionally.

The fix dispatches every entry - the fact gatherer for a setup-family
entry, the entry's own plugin for anything else (in-process through the fat
plugin binary's dispatch table, see `in_process_module_dispatch.cr`) - and
merges like real's `_combine_task_result`.

## Fixture

Minimal repro (implicit gather + a `package_facts`-only FACTS_MODULES list,
membership probes only: `package_facts`' own payload is the live package
list). `expected.out` captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
