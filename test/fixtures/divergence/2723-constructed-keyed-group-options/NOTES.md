# #2723 - constructed plugin: keyed_groups options and strict

- Issue: https://github.com/weirdbricks/krikri/issues/2723
- Class: inventory plugin (`constructed` option handling)

**What diverged.** `apply_constructed_options` ignored most of real's
`Constructable` option surface:

- `strict: true` was never honored, so a compose expression, group
  condition or keyed_group key that failed was always swallowed.
- `keyed_groups[].default_value` was unused, so an empty (`''`/`None`) key
  produced `<prefix>_undefined` instead of the fallback name.
- `keyed_groups[].parent_group` was ignored, so no parent group was created
  and no generated group was made its child.
- `keyed_groups[].trailing_separator: false` was ignored, so an empty
  mapping value produced `<key>_<separator>` instead of `<key>`.
- A mapping-valued key used only the mapping's KEYS; real names each group
  `'%s%s%s' % (gname, sep, gval)`, keeping two different values of the same
  key apart.
- A non-string scalar key (int/bool/number) silently became a group; real
  fails the source with "Invalid group name format".

All of that now follows ansible-core 2.21.6's `_add_host_to_composed_groups`,
`_add_host_to_keyed_groups` and `_set_composite_vars`.

**Not implemented: `use_vars_plugins`.** Real re-runs the vars plugins at
constructed time so `host_vars/`/`group_vars/` files are visible to the
expressions. krikri has no equivalent, and its group_vars/host_vars files
are baked in by the single precedence pass after every source - so a
constructed source sees inline host/group vars (which `get_group_vars` also
sees) but not the var files, exactly as real behaves with
`use_vars_plugins: false`. A playbook relying on `use_vars_plugins: true`
would still diverge; the inverse gap (vars files *not* leaked into
constructed expressions) is now correct.

**Strict failure reporting.** Under `strict: true` krikri now fails the
source with real's own message text (`Could not set ...` / `Could not add
host ... to group ...` / `Could not generate group ...`), but the surrounding
warning block is per-SOURCE in krikri where real prints one warning per
attempted plugin, so a strict-failure case cannot be pinned byte for byte in
this corpus. The unit specs in `test/unit/inventory_plugins_test.cr` cover
that path instead. Granularity also differs: real fails only the constructed
FILE and keeps the directory's other sources, while krikri reports one
failure per `-i` source, so a directory holding one is dropped whole - that
warning reporting lives outside this fix.

**Fixture.** `inventory.ini/` is the directory inventory (00-hosts.yml +
01-constructed.yml); the playbook prints `group_names` for both hosts. The
constructed source declares `default_value` on an empty key, a mapping key
with a `parent_group`, and a mapping key with `trailing_separator: false`;
`env.txt` pins `PYTHONWARNINGS=ignore` for this box's capture-machine
cryptography warning (same as 2738).
