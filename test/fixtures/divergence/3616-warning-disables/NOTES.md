# #3616 - LOCALHOST_WARNING and INVENTORY_UNPARSED_WARNING ignored

- Issue: https://github.com/weirdbricks/krikri/issues/3616
- Area: ansible.cfg / environment warning toggles

**What diverged.** Setting `ANSIBLE_LOCALHOST_WARNING=0` and
`ANSIBLE_INVENTORY_UNPARSED_WARNING=0` still printed the "provided hosts
list is empty" and "No inventory was parsed" warnings. Both settings are now
read env-over-ini with a true default (`[defaults] localhost_warning`,
`[inventory] inventory_unparsed_warning`) and gate their warnings in the
playbook CLI and `InventoryParser.validate`. The `Unable to parse` warning
for an explicit bad source is not one of those toggles and remains.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
