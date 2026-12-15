# #2853 - a `hosts: all` play runs named-group hosts before ungrouped ones

- Issue: https://github.com/weirdbricks/krikri/issues/2853
- Class: inventory parse (host enumeration order)

**What diverged.** With `[web] w1` and `[ungrouped] u1, u2`, real iterates
`u1, u2, w1` and krikri iterated `w1, u1, u2`. Real's inventory data makes
`ungrouped` the FIRST child of `all` at construction
(`InventoryData.__init__`: `add_child('all', 'ungrouped')`), and
`reconcile_inventory` then adds every group with no parent as `all`'s next
child, in group-creation order. A `hosts: all` pattern resolves through
`all.get_hosts()`, i.e. `get_descendants(include_self=True,
preserve_ordering=True)` - `all`'s own members first, then its child groups
in that insertion order. krikri special-cased `all` to the raw host
insertion order instead, so it followed the order the files declared hosts
in (here: `[web]` first).

krikri now writes the same child edges (`all` -> `ungrouped` at
construction, every parentless group after the merge) and enumerates `all`
the way real does. The order is observable under `serial:`, `run_once:`
and `-f 1`, and in every per-host line of the transcript; this case pins
`-f 1` in `flags.txt` so the recording is sequential too.

**Fixture.** `inventory.ini` is the issue's inventory; the playbook prints
`inventory_hostname` per host. `env.txt` pins `PYTHONWARNINGS=ignore` for
this box's capture-machine cryptography warning (same as 2714/2738).
