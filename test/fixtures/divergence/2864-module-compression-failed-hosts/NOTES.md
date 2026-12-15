# #2864 - ansible_module_compression and ansible_failed_hosts magic vars are missing

- Issue: https://github.com/weirdbricks/krikri/issues/2864
- Class: missing magic variable.

## What diverged

Real's PlayContext binds `ansible_module_compression` (the
DEFAULT_MODULE_COMPRESSION constant, "ZIP_DEFLATED") and
`ansible_failed_hosts` (the hosts that failed the enclosing block; an empty
list outside a rescue). Neither existed in krikri, so `| default('UNDEF')`
rendered UNDEF and `lookup('varnames', ...)` could not see them.

## What this fix reproduces

Both names are bound as magic vars with real's values, so `is defined`,
`| default(...)` and `varnames` all agree. ansible_failed_hosts is pinned to
`[]`, which is what real reported for the same single-host play both outside
and inside a block's rescue (this engine does not track a rescue's failed-host
list). Real's per-host `hostvars` entry does NOT carry either name, so neither
is added there.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 (`ANSIBLE_PLAYBOOK_BIN=/usr/local/bin/ansible-playbook`).
