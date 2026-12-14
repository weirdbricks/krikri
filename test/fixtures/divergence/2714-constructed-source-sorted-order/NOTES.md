# #2714 - constructed inventory source deferred past later-sorted sources

- Issue: https://github.com/weirdbricks/krikri/issues/2714
- Class: inventory parse (directory source ordering)

**What diverged.** In an inventory DIRECTORY, krikri collected every
`plugin: constructed` source and applied them all after every other source
had been merged. Real ansible processes a directory's sources in sorted
filename order, and a constructed source only transforms hosts that already
exist at its own position, so `00-constructed.yml` here runs before any host
is declared and creates nothing - krikri's `made` group held `app1`.

`parse_directory` now applies a constructed source where it sorts (see
`apply_constructed_source`), against only the hosts merged so far, with the
inline group vars of their groups merged for that step and rolled back
afterwards (real's `get_group_vars` reads them, but they are not host vars).

**Fixture.** `inventory.ini/` is the directory inventory (00-constructed.yml
+ 01-hosts.ini); the playbook prints `group_names`, which is `["app"]` on real
ansible-core 2.21.6 and was `["app", "made"]` before the fix. `env.txt` pins
`PYTHONWARNINGS=ignore` for this box's capture-machine cryptography warning
(same as 2738).
