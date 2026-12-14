# #2822 - constructed: use_vars_plugins only reproduces host_group_vars

- Issue: https://github.com/weirdbricks/krikri/issues/2822
- Parent: #2811 (which added the `host_group_vars` half of `use_vars_plugins`)
- Class: inventory plugin (`constructed` option handling / vars plugins)

**What diverged.** #2811 made `use_vars_plugins: true` layer
`host_vars/`/`group_vars/` files from the sources processed so far, but real's
`constructed` plugin does not load those files itself: it calls
`get_vars_from_inventory_sources(loader, inventory.processed_sources,
entities, 'all')` (constructed.py's `host_groupvars`/`host_vars`) and so runs
EVERY enabled vars plugin while it builds the variables its compose/groups/
keyed_groups expressions read. A custom `vars_plugins/*.py` plugin that
contributes a variable for a host therefore reached real's `compose:` and
left krikri's undefined, while the same variable was still defined at TASK
time (krikri's post-parse vars-plugin pass, issue #1474) - so only the
composed value diverged.

**Real behavior, established against 2.21.6** with `ansible-playbook` and
`ansible-inventory`, a playbook-adjacent `vars_plugins/` and an inventory
directory:

- the plugins are asked per host: one call with `host.get_groups()` (the
  mid-parse list, so the implicit `all`/`ungrouped` only when a previous
  source declared the host under them, as in #2811), then one call with the
  host alone. `path` is the directory of each processed inventory source, and
  only `inventory.processed_sources` (sources parsed before the constructed
  file) is passed - never the playbook directory.
- a plugin whose own `stage` option is `inventory` or `task` contributes
  NOTHING at constructed time: `_plugin_should_run` is asked for stage `all`
  and only `all` (or no stage option at all, with the global
  `run_vars_plugins` being `demand`/`start`) admits it. Such a plugin can
  still be defined at task time; the case pins both halves.
- precedence, confirmed value by value: inline group vars < the plugins'
  group-tier values < `group_vars/<group>` files, then the group layers <
  the host's inline vars < the plugins' host-tier values < `host_vars/<host>`
  files. `host_group_vars` runs after a legacy plugin inside one source, so
  its files win over a legacy plugin for the same key; the plugins win over
  inline inventory vars because the plugin pass runs after
  `get_group_vars`/`host.get_vars()`.
- real calls `get_all_host_vars` twice per host (before compose, and again
  after compose so groups/keyed_groups see composed vars), so a plugin is
  invoked four times per host per source. krikri runs the same entities once
  per tier.

**Fixed.** `use_vars_plugins: true` now computes the custom vars plugins'
per-host group and host tiers through `PythonVarsRunner` against the
mid-parse host/group view and the processed source directories, and layers
them at real's positions (group tier after the inline group vars and under
the group files, host tier after the inline host vars and under the
`host_vars` file), with the plugin-side `stage` gate and `REQUIRES_ENABLED`
handling the task-stage pass already used. The whole layer is still rolled
back after the constructed source, so the later precedence pass is unchanged.

**Remaining, not claimed.** A vars plugin that lives inside a collection
(enabled by FQCN in `vars_plugins_enabled`) is not executed at all, at
constructed OR task time: krikri's controller wrapper loads plugin files by
path and has no collection-loader seam, and it registers the plugin under a
synthetic module name so a collection plugin's own imports would not resolve.
Confirmed against 2.21.6 with an `ns.col.colvars` plugin (it contributes
`col_var` to real and nothing to krikri); this is now a deliberate limit in
`KNOWN_MISSING.md` ("Vars plugins: legacy `.py` plugins run, collection
plugins do not"). Also unchanged from #2811: two sibling groups whose
`group_vars` files set the same key are combined in a Python set-walk order
krikri does not reproduce (it uses `(depth, name)`), `hash_behaviour=merge`
is not modeled, and a plugin whose `get_vars()` raises becomes a warning in
krikri where real fails the inventory source.

**Fixture.** `vars_plugins/custom_vars.py` is a legacy plugin with no `stage`
option: it returns host vars, a group var for `app`, and a conflicting key
for both tiers. `vars_plugins/task_stage_vars.py` pins `stage: task`, so its
`task_stage_var` must reach the task but not a compose expression.
`inventory.ini/` holds `00-hosts.ini` (host `app1` under `[app]`),
`group_vars/app.yml` and `host_vars/app1.yml` for the precedence checks, and
`01-constructed.yml` composes six values. `expected.out` was captured from
pinned ansible-core 2.21.6 by `bin/krikri-capture-case` (this worker has the
2.21.6 entry points in `/usr/local/bin`, so it was captured with
`ANSIBLE_PLAYBOOK_BIN=/usr/local/bin/ansible-playbook`); `env.txt` pins
`PYTHONWARNINGS=ignore` for this capture box's cryptography warning, same as
#2811/#2723.
