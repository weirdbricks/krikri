# #2811 - constructed: use_vars_plugins is unsupported

- Issue: https://github.com/weirdbricks/krikri/issues/2811
- Class: inventory plugin (`constructed` option handling / vars plugins)

**What diverged.** ansible-core's `constructed` plugin has a
`use_vars_plugins` option (default `false`). With `true`, its `parse`
calls `get_vars_from_inventory_sources` for every source in
`inventory.processed_sources` (the sources parsed BEFORE this one) and
layers the `host_group_vars` results onto the vars its compose/groups/
keyed_groups expressions see. krikri ignored the option entirely: vars
files were only ever applied by the single precedence pass AFTER every
source, so a constructed source could never read `group_vars/` or
`host_vars/`.

The inverse half was wrong too. Real's `Constructable.get_all_host_vars`
merges `get_group_vars(host.get_groups())`, and mid-parse `host.groups`
holds only the host's groups plus their explicit parents - the implicit
`all` has no parent edge, so `[all:vars]` never reached a constructed
expression unless an earlier source declared the host under `all`
(`[all]` in an INI section, or a YAML `all: hosts:`). krikri's constructed
step used the ordinary group-var pass, which applies `all`'s inline vars
to every host, so `[all:vars]` leaked into compose expressions.

**Real behavior, established against 2.21.6.** `ansible-inventory -i <dir>
--list` and `ansible-playbook`, both directions:

- `use_vars_plugins: false`: `group_vars/<direct group>` and
  `host_vars/<host>` files are invisible; inline host and inline group
  vars (including `[all:vars]`, `[app:vars]`, parent groups) are visible;
  `all`'s inline vars only when the host is directly under `all`.
- `use_vars_plugins: true`: `group_vars/<group>` for every group in
  `host.get_groups()` and `host_vars/<host>` from every previously
  processed source become visible. Precedence within one host is real's
  own: group layers (inline group vars, then the group files), then the
  host's own inline vars, then the host_vars file.
- `group_vars/all.yml` applies only when the host is directly in `all`
  (the documented "implicit groups need to be explicitly defined in any
  previous inventory" caveat): an INI `[all]` section or YAML `all:
  hosts:` counts, a plain `[all:vars]` block does not.
- a group's `group_vars` file is visible when the host is in a CHILD of
  that group: `Group.add_child_group` calls `Host.populate_ancestors` for
  the child's existing hosts, so the explicit parent is in
  `host.get_groups()`.
- a playbook-adjacent (`playbook_dir/group_vars`) or role vars file is
  NOT visible to the constructed expressions even with `true` - the vars
  plugin is only run against inventory source directories. Both engines
  already agree on that.
- an expression referencing a var no source/group file loaded stays
  undefined: skipped under `strict: false`, which the case pins.

**Fixed.** `apply_constructed_source` now builds real's expression view
directly: inline vars of the host's groups plus explicit ancestors (`all`
only when declared), and, under `use_vars_plugins: true`,
`group_vars`/`host_vars` files layered from the sources processed so far,
in real's order. The layered vars are still rolled back after the
constructed pass, so the later precedence pass is unchanged.

**Remaining, not claimed.** Only the `host_group_vars` vars plugin is
reproduced. Real runs every enabled vars plugin (including collection and
custom ones, honouring each plugin's `stage` setting) at constructed time;
a role/playbook relying on a custom vars plugin is still a divergence.
Two sibling groups whose `group_vars` files set the same key are combined
in real's `host.groups` insertion order, which is a Python set walk for
ancestors; krikri uses `(depth, name)`, so such a conflict can pick a
different winner. `hash_behaviour=merge` is not modeled (krikri overwrites),
as before. A constructed source reached as its own `-i` file (rather than
inside a directory) still sees an empty inventory, a pre-existing krikri
limitation outside this fix.

**Fixture.** `inventory.ini/` is the directory inventory: `00-hosts.ini`
declares `app1` under `[app]` and an `[all:vars]` block, `01-constructed.yml`
sets `use_vars_plugins: true`, `group_vars/app.yml` and
`host_vars/app1.yml` carry the file vars, `group_vars/other.yml` belongs
to a group no host is in. `expected.out` was captured from pinned
ansible-core 2.21.6 by `bin/krikri-capture-case`; it pins file visibility,
the group-file < inline-host < host-file precedence, and that neither
`all`'s inline vars nor an unloaded group's file reaches the expressions.
`env.txt` pins `PYTHONWARNINGS=ignore` for this box's capture-machine
cryptography warning (same as 2723).
