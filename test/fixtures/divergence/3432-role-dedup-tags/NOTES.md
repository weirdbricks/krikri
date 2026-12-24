# #3432 / #3433 - role entries that differ only in tags were collapsed into one run

- Issue: https://github.com/weirdbricks/krikri/issues/3432
- Duplicate: https://github.com/weirdbricks/krikri/issues/3433
- Role shape: `shared` (one debug task); `pair_meta` and `never_meta` depend on it
  through meta/main.yml, and the play's `roles:` lists name it directly
- Class: a task real runs that krikri skipped as a duplicate (missing TASK banner
  and `shared task` result; the PLAY RECAP `ok=` counter)

**What diverged.** The role dedup key in `RoleLoader.role_dedup_key` had lost the
entry's `tags:` component, though the comments on `role_dedup_tags` and
`role_dedup_key` say tags are part of the identity. Two invocations of one role that
differ only in tags therefore shared one key, and krikri ran the second as a
duplicate:

- `pair_meta` depends on `shared` with `tags: [alpha]` and with `tags: [beta]`:
  real runs `shared` twice, krikri once.
- a play's `roles:` list with `shared` tagged `alpha` and `shared` tagged `beta`:
  real runs it twice, krikri once.
- a play's `roles:` list with `shared` tagged `never` before an untagged `shared`:
  real runs the untagged one, krikri dropped it at load time (the `never` entry had
  claimed the key), so it ran nothing.

**Why.** `Role#_get_hash_dict` (ansible-core 2.21.6, `playbook/role/__init__.py`)
puts `'tags': self.tags` into the hash, and `Role.__eq__` compares it. The play's
role cache (`Play._get_cached_role`) is keyed on that equality, and `PlayIterator`
skips a task only when the cached role's `_completed` is set for the host, so two
entries whose own `tags:` lists differ are two roles, and both run. Only the entry's
OWN tags count: a parent entry's `tags:` is pushed onto its dependencies' tasks but
is not part of their identity (a `shared` reached from a `tags: [x]` parent and from
an untagged one still runs once, checked live). The tags are compared as an ordered
list, as Python compares them.

The companion case `3432-role-dedup-tags-never-selected` pins the same identity under
`--tags never`.
