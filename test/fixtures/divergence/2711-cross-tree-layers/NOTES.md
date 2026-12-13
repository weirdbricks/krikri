# #2711 - inventory vars lost to the playbook tree in two directions

- Issue: https://github.com/weirdbricks/krikri/issues/2711
- Class: inventory variable precedence (inventory tree vs playbook tree)

**What diverged.** `inventory.ini/` is an inventory directory carrying its
own host_vars/group_vars trees; the playbook beside it has its own. Real
2.21.6 gives the inventory host_vars file priority over a playbook
group_vars file, and the inventory group_vars/web file priority over the
playbook group_vars/all file. krikri let the playbook tree replace every
inventory-applied key, inverting both.

**Fixture.** `v_inv_host` (inventory host_vars vs playbook group_vars),
`v_inv_group` (inventory group_vars vs playbook group_vars/all), and
`v_inline` (playbook host_vars vs the inventory inline host line) pin the
three host/group relationships. `v_depth` pins the same-tree tree rule: a
playbook named-group file beats a DEEPER inventory named-group file,
because the playbook tree is simply the last tree in the named-group file
layer. `expected.out` was captured from real ansible-core 2.21.6.
