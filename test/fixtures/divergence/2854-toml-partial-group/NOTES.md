# #2854 - a failed TOML/YAML source keeps the groups it already declared

- Issue: https://github.com/weirdbricks/krikri/issues/2854
- Class: inventory parse (failed source rollback)

**What diverged.** In an inventory DIRECTORY holding a valid `a.ini` and a
`c.toml` whose `[three]` group has `hosts = ["c1"]` (a list, which the TOML
plugin refuses: `hosts` must be a table), real prints the same plugin
warning krikri prints and still reports `"three": []` in `groups`. krikri
parsed every source into a fresh Inventory and merged it only on success,
so the group the failing document had already declared vanished.

Real never rolls a source back: an inventory plugin is handed the ONE
shared `InventoryData` and mutates it as it walks the document, so the TOML
plugin's `add_group` (which runs before it type-checks `hosts`) survives
the failure - as do the groups a YAML document declared before its bad
entry. Both now raise a `PartialInventoryError` carrying the partially
built inventory, which the caller merges into the run exactly like the ini
plugin's own partial parse (`IniInventoryError` is that same class).

**Fixture.** `inventory.ini/` is the directory inventory from the issue
(a.ini + c.toml) and the playbook prints `groups['three']`. `env.txt` pins
`PYTHONWARNINGS=ignore` for this box's capture-machine cryptography warning
(same as 2714/2738).
