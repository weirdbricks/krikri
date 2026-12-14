# #2835 - a collection playbook's HANDLER runs the collection's python module

- Issue: https://github.com/weirdbricks/krikri/issues/2835
- Residual of: https://github.com/weirdbricks/krikri/issues/2826 (#2816/#2821)

**What diverged.** A handler in a play loaded by
`import_playbook: ns.col.thing` inherits that collection as the play's default
(#2816), so a bare `thing_mod:` handler resolves to `ns.col`'s
`plugins/modules/thing_mod.py` and real runs that file on the target. krikri's
handler path only had the source-LESS half of the unavailable-module guard: it
skipped a handler whose name resolved to no python source at all, but a name
WITH a playbook-adjacent collection source fell through to the plugin binary
dispatch, which has no binary for it, and the whole run died on an unhandled
`Plugin binary not found: thing_mod` (rc=1, no PLAY RECAP, no `ok:` line). The
regular task path already dispatched the same source through
`PythonModuleRunner` (#2816/#2821); only `executor_handlers.cr` was missing it.

**Fixture.** The playbook-adjacent `collections/ansible_collections/ns/col`
tree ships `plugins/modules/thing_mod.py`, a module only it provides. Its
`playbooks/thing.yml` notifies four handlers at once: an unqualified
`thing_mod:` (the diverging case), a bare `debug:` (a builtin, which must keep
working), an FQCN `ns.col.thing_mod:`, and two `debug:` dumps of the
collection handlers' registered results, so the transcript shows WHICH module
ran rather than just an `ok:` line (real does not dump a custom module's result
at default verbosity). `playbook.yml`'s top-level play has its own `debug:`
handler, the non-collection-playbook control.

**Behaviour confirmed against real ansible-core 2.21.6** (all pinned by
`expected.out`):

- the unqualified `thing_mod:` handler runs `ns.col`'s python module on the
  target (its registered result is `{"changed": false, "failed": false,
  "msg": "collection-module-ran"}`),
- the FQCN `ns.col.thing_mod:` handler runs the same module,
- the bare `debug:` handler still runs core's debug action plugin
  (`builtin-handler-ran`), the collection scoping does not shadow it,
- a handler in a top-level play of a playbook that imports no collection
  playbook is unaffected (`top-level-handler-ran`),
- handlers run in `handlers:` definition order, and a handler's `register:`
  is visible to the handlers that follow it in the same flush.

`expected.out` is real ansible-core 2.21.6.
