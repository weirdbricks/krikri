# #3551 - role meta `dependencies: {}` (empty mapping) refused at load

- Issue: https://github.com/weirdbricks/krikri/issues/3551
- Roles: salandur.apache2 (also reported for xtrinch.kiosk, same root),
  whose `meta/main.yml` ends with `dependencies: {}`
- Reached through a play-level `roles:` entry

**What diverged.** Krikri refused the empty mapping at load (rc=4,
"Expected role dependencies to be a list.", Origin at the `dependencies:` line)
and ran no tasks. Real ansible-core 2.21.6 accepts it: `RoleMetadata._load_dependencies`
guards with Python `if ds:`, and `{}` is falsy, so the role has no dependencies.
The role's tasks then run normally (in the real role, the apt task fails on its
own; the task is minimized here to a debug task so the corpus case does not
mutate the host).

**Fix.** `meta_dependencies` treats every Python-falsy value (absent, null,
false, 0, 0.0, "", [], {}) as no dependencies; only truthy non-list values are
refused. A refused value's Origin now points at the meta document's root mapping
(real's `obj=self._ds`), not the `dependencies:` key.

**Fixture.** `bin/krikri-capture-case` recorded `expected.out` from real
ansible-core 2.21.6. The sibling `3551-dependencies-truthy-mapping` case pins a
non-empty mapping being refused with that Origin.
