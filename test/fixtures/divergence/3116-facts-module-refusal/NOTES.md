# 3116 - `facts:` is not a module in ansible-core 2.21.6

- Issue: https://github.com/weirdbricks/krikri/issues/3116
- Modules: `facts` (removed from ansible-core in 2.21; `setup` is the module)
- Class: tier-1 behaviour (playbook-load refusal + exit code vs a full run)

## What diverged

A task naming `facts:` (or `ansible.builtin.facts:` / `ansible.legacy.facts:`)
makes real `ansible-playbook` 2.21.6 refuse the whole playbook while loading
it: nothing runs, stdout is empty, stderr carries
`[ERROR]: couldn't resolve module/action 'facts'. This often indicates a
misspelling, missing collection, or incorrect module path.` plus the task's
Origin block, and the exit status is 4. krikri resolved the name through its
plugin registry (`facts` was setup's alias through 2.20), ran the whole play
as a `setup:` gather and exited 0.

## Why

`module_registry.cr`'s AVAILABLE_PLUGINS registered `ansible.builtin.facts`
as a working alias ("Ansible treats facts as setup's alias") because the
plugins/facts.cr binary exists for the engine's own gather path. But
ansible-core 2.21 removed the `facts` module with no runtime redirect
(2.21.6 ships only `setup`/`gather_facts`/`dnf` of that family), so the NAME
resolves nowhere on the pinned parity target - the load-time
couldn't-resolve refusal, not a run. The three spellings are now
REMOVED_MODULE_TOMBSTONES entries (generic nil wording: real's message names
the as-written spelling), while the binary and its registry entry stay for
the internal gather path.

## Fixture

Minimal repro (one bare `facts:` task, no role); `expected.out` was captured
from real ansible-core 2.21.6 with `bin/krikri-capture-case`, which also
wrote `exit_code.txt` (rc=4 is part of the refusal shape). The
`ansible.builtin.`/`ansible.legacy.` spellings take the same path and are
pinned by `test/unit/tombstoned_module_refusal_test.cr`.
