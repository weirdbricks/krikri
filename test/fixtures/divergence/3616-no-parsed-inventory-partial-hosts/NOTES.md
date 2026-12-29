# #3616 - no parsed inventory must not reconcile partial hosts

- Issue: https://github.com/weirdbricks/krikri/issues/3616
- Area: inventory source failure / ungrouped reconciliation

**What diverged.** `parse_sources` called `reconcile_ungrouped!`
unconditionally, so hosts left behind by a source that failed were linked
under `all`/`ungrouped` and ran under `hosts: all`. Real's
`InventoryManager.parse_sources` only reconciles when at least one top-level
source parsed; partial hosts stay reachable by name (`hosts: b1`) but are
invisible to `all`/`*`. Reconciliation now runs only when a source parsed.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
