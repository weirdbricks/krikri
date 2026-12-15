# 2898 - gather_facts ignores ansible_facts_modules / FACTS_MODULES

- Issue: https://github.com/weirdbricks/krikri/issues/2898
- Playbook: the issue's repro, with `hosts: localhost` against the corpus
  inventory. Real's transcript: `ansible-core 2.21.6`,
  `bin/krikri-capture-case`.

## What diverged

Real's `gather_facts` action (plugins/action/gather_facts.py) builds the
module list it runs from the FACTS_MODULES configuration - the
`ansible_facts_modules` variable outranks `ANSIBLE_FACTS_MODULES`, whose
default is `['smart']`. `smart` is a sentinel replaced by
`ansible.legacy.setup`, and every remaining name is dispatched as a
module. A name that resolves to no module fails the whole task:

```
[ERROR]: Task failed: The module bogus_facts_module was not found in configured module paths
fatal: [localhost]: FAILED! => {"changed": false, "msg": "Task failed: The module bogus_facts_module was not found in configured module paths"}
```

with recap `failed=1` and rc 2.

krikri read the setting nowhere and always ran its native setup body, so
the same playbook reported `ok: [localhost]`, recap `ok=1`, rc 0 (plus
the interpreter-discovery warning real never prints, because it never
runs a module here).

## What this case pins

The explicit `gather_facts:` task on a `gather_facts: false` play with
`ansible_facts_modules: [bogus_facts_module]`: the collapsed
`[ERROR]: Task failed: <message>` block at the task's Origin, the
`fatal:` line, and the failed recap. The capture also records real's
exit status (2) in `exit_code.txt`.

`expected.out` is real ansible-playbook 2.21.6's transcript for this
playbook and inventory, captured with `bin/krikri-capture-case`, never
krikri's own output.
