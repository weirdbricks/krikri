# #2821 - a collection playbook's unqualified name runs the collection's ACTION plugin

- Issue: https://github.com/weirdbricks/krikri/issues/2821

**What diverged.** Real resolves a task's action plugin before its module:
`TaskExecutor._get_action_handler` lets the action loader search the task's
collection scope first and ansible-core's own action plugins afterwards.
When `import_playbook: ns.col.thing` loads a play from a collection, that
collection is the play's default collection (#2816), so a bare `shout:` in
that play finds `ns.col`'s `plugins/action/shout.py` and runs it on the
controller - the task result is the plugin's own returned dict. krikri only
looked for the collection's `plugins/modules/<name>.py` (and, for an ACTION
plugin name, either a builtin action or no source at all), so the task was
skipped as unimplemented and the run exited 4.

**Fixture.** The playbook-adjacent `collections/ansible_collections/ns/col`
tree ships action plugins only (`shout`, `ping`, `debug`), an action+module
pair (`pair`, where real runs the action plugin), and `ns/other` ships an
action plugin (`away`) for an FQCN call from the collection play. The entry
play has a play with an explicit `collections: [ansible.builtin]` scope before
the import, and a play after it, to pin the scoping boundaries.

**Behaviours confirmed against real ansible-core 2.21.6** (all pinned by
`expected.out`):

- a collection action plugin with no module file runs (`shout` ->
  `collection-action-shout-ran`), from a play loaded out of the collection
  playbook and from a top-level play the default collection leaks into,
- when the collection ships BOTH, `plugins/action/<name>.py` wins and the
  module file never runs (`pair` -> `collection-action-pair-ran`),
- the action loader walks the task's collection scope before core's own
  action plugin names: the collection's `debug` action plugin runs for a bare
  `debug:` (its own msg, and it is not builtin debug's), and its `ping` action
  plugin runs instead of core's `ping` MODULE,
- an FQCN names its own collection: `ns.other.away:` runs `ns/other`'s
  action plugin from inside the `ns.col` play,
- a play that writes its own `collections: [ansible.builtin]` before the
  import keeps core's debug and core's ping, unaffected by the adjacent
  collection tree,
- executing the plugin means running its `ActionModule` on the controller,
  the same `PythonActionRunner` path a role's own `action_plugins/*.py`
  takes; its returned dict is the task result (`changed`/`failed` backfilled
  like real's task executor does).

A bare collection action name in a playbook that names no collection stays
unresolved, as before (real refuses such a playbook at load; that pre-existing
unknown-name difference is not part of this case).

`expected.out` is real ansible-core 2.21.6.
