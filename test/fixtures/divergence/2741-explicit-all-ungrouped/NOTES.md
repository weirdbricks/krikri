# #2741 - a host under explicit [all] reported group_names []

- Issue: https://github.com/weirdbricks/krikri/issues/2741
- Class: inventory group membership (`ungrouped` reconciliation)

**What diverged.** Real's `InventoryData.reconcile_inventory()` puts every
host that belongs to no group other than the implicit `all` into
`ungrouped`, and `group_names` excludes `all`. A host declared under an
explicit `[all]` therefore reads `["ungrouped"]`; krikri recorded only its
`all` membership, so `groups_for` produced an empty list.

**Fixture.** A directory source pins all four shapes in one transcript: a
host under an explicit `[all]` (`hosts.ini`), a host above any section, a
host in `[web]` under `[all:children]`, and a host in the `hosts:` of a YAML
inventory's `all:` (`hosts.yml`). Each is addressed by one play of its own
so the transcript does not depend on the order real iterates multiple hosts
in - real's order over several hosts in one play is not stable across runs
(observed with these hosts). `expected.out` was captured from real
ansible-core 2.21.6.
