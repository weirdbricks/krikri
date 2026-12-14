# #2816 - a collection playbook scopes unqualified names to its collection

- Issue: https://github.com/weirdbricks/krikri/issues/2816

**What diverged.** When `import_playbook: ns.col.thing` loads a play from a
collection's `playbooks/` directory, real's PlaybookInclude sets
`AnsibleCollectionConfig.default_collection = ns.col` and never restores it.
Every play's `collections:` then has that collection prepended, so a bare
`thing_mod:` resolves to `ns.col.thing_mod` before `ansible.builtin.thing_mod`.
krikri resolved bare names as builtin/global only, so the task took the
unavailable-module skip (`Task 'thing_mod' uses unimplemented plugin`, exit 4).

**Fixture.** The playbook-adjacent `collections/ansible_collections/ns/col` tree
ships `plugins/modules/thing_mod.py` (a name only it provides) and
`plugins/modules/ping.py` (a name core also provides). `playbook.yml` imports
`ns.col.thing`, whose play calls both unqualified and then relatively imports
`inner.yml`, which calls `inner_mod` unqualified.

**Behaviours confirmed against real ansible-core 2.21.6** (all pinned by
`expected.out`):

- a collection-only unqualified module runs from the collection
  (`thing_mod` -> `collection-module-ran`),
- a name BOTH provide goes to the collection when core implements it as a
  MODULE (`ping` -> `collection-ping`). Core's ACTION-plugin names still win:
  the collection's `plugins/modules/debug.py` never runs because
  `ansible.builtin.debug` is an action plugin (the play's `debug:` tasks are
  core's),
- a top-level play that writes its OWN `collections: [ansible.builtin]`
  before the import stays on core (`explicit_ping.ping` -> `pong`): its list
  was loaded while no default existed and is never re-derived, unlike a play
  that wrote none,
- a playbook relatively imported from inside the collection inherits the
  same default (`inner_mod` runs from `ns.col`),
- the default LEAKS to top-level plays in the importing playbook, including a
  play listed BEFORE the import: a play loaded with no default leaves the
  field unset, and real post-validates it at run time, after every import has
  set the final value (both `before_ping` and `after_ping` are
  `collection-ping`). With two collection imports the before-play follows the
  LAST one, and an FQCN import of a second collection switches the default for
  the plays loaded after it, verified separately,
- top-level plays in a playbook that imports no collection playbook are
  unaffected,
- unqualified FILTERS and LOOKUPS are NOT scoped by the default: real answers
  `No filter named 'shout'` and `The lookup plugin 'collookup' was not found`
  and krikri already matched both, so nothing about templating changed here.

`expected.out` is real ansible-core 2.21.6.
