# #2826 - a templated action name in a collection playbook resolves through its collection

- Issue: https://github.com/weirdbricks/krikri/issues/2826

**What diverged.** A task written through the legacy `action:`/`local_action:`
directive whose module NAME is a template (`action: {module: "{{ which }}"}`
or `action: "{{ which }}"`) is resolved by real at run time through the
task's own `collections:` scope - which, for a play loaded from a collection
playbook, carries `AnsibleCollectionConfig.default_collection` (#2816). Real
therefore runs the playbook-adjacent
`collections/ansible_collections/ns/col/plugins/modules/thing_mod.py`.
krikri resolved such a name against its baked tables only (no scope, no
adjacent tree), so the task failed with
`couldn't resolve module/action 'thing_mod'` and never ran. The literal
`thing_mod:`, `action: thing_mod` and `action: {module: thing_mod}` forms
already matched; only the run-time (templated) resolution was missing the
scope.

**Fixture.** `playbook.yml` imports `ns.col.thing`, whose play calls the
collection-only module `thing_mod` through every directive form: plain
module key, literal mapping `action:`, literal string `action:`, and the
templated mapping/string/`local_action:` forms, plus a templated FQCN
(`ns.col.thing_mod`). The collection also ships its own `ping` module, so a
templated name that resolves to `ping` pins the "scope before builtin"
order, and a templated name that resolves to `debug` pins that a builtin
ACTION plugin name still resolves to core.

**Behaviours confirmed against real ansible-core 2.21.6** (all pinned by
`expected.out`):

- a templated mapping/string/`local_action:` name reaches the collection's
  module file and runs it (`thing_mod` -> `collection-module-ran`),
- a templated FQCN (`ns.col.thing_mod`) reaches it too,
- a templated name both core and the collection implement (`ping`) goes to
  the collection's module (`collection-ping`), exactly like the literal
  form,
- a templated name core implements as an ACTION plugin (`debug`) runs core's
  action plugin (`builtin-action-plugin-ran`); the collection ships no
  action plugin for it,
- the templated forms print the same mapping-form `action` deprecation as
  the literal mapping form, with the same Origin,
- a playbook that imports no collection playbook is unaffected: its
  templated `action:` names resolve against the builtin/global tables
  exactly as before (verified separately against 2.21.6; not part of this
  fixture, which imports one).

`expected.out` is real ansible-core 2.21.6.

Left to #2821: a collection ACTION plugin named by these forms, which needs
the executor's python-action dispatch for a collection scope.
