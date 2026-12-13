# 2630 - add_host rejects an empty group name after mutating the inventory

- Issue: https://github.com/weirdbricks/krikri/issues/2630
- Playbook: hand-written from the review the issue asked for (kpg's
  add_host chaos playbooks generate `groups:` values of every shape,
  `""` included). Real's transcript: `ansible-core 2.21.6`,
  `bin/krikri-capture-case`.

## What diverged

Real's `add_host` hands the (already stripped) group names to
`InventoryData.add_group`, which raises
`AnsibleError("Invalid empty/false group name provided: %s")` for an empty
one. That surfaces as a plain task failure whose `msg` already carries the
`Task failed: ` prefix and whose `[ERROR]` block is a single collapsed
segment at the TASK's Origin - and it fires from inside
`add_dynamic_host`'s group loop, i.e. AFTER the host has been added to
`'all'` and its vars merged, and BEFORE the groups that follow the empty
one are created.

krikri silently dropped empty names while parsing `groups`/`group`, so the
task succeeded, created every other group, and the play kept going.

## What this case pins

The failing task (`groups: [kg2, "", kg3]`, `ignore_errors: true`) and -
through the second task - what the failure left behind: the host is in
`groups['all']`, its `myvar` is visible in `hostvars`, `kg2` was created
before the empty name was reached, `kg3` was not, and the registered
result is `{"changed": false, "failed": true, "exception": "(traceback
unavailable)", "msg": "Task failed: Invalid empty/false group name
provided:"}`.

`expected.out` is real ansible-playbook 2.21.6's transcript for this
playbook and inventory, captured with `bin/krikri-capture-case`, never
krikri's own output.
