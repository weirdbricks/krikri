# #2092 - robertdebock.autofs: a skipped block's child still evaluated its own when:

- Issue: https://github.com/weirdbricks/krikri/issues/2092
- Role: `robertdebock.autofs` (ubuntu, round `logs___1796038575`)
- Class: output gap - an extra `[ERROR]: A 'when' expression failed` block on
  stderr

**What diverged.** The role's "Configure autofs_maps" block is gated on
`when: autofs_maps is defined`, and the role leaves `autofs_maps` at its
commented-out default, so the block is skipped. Its "Create mountpoints"
child loops over `{{ autofs_maps }}` and its own `when:` list dereferences
`item`. Both engines print the same single `skipping:` line, but krikri ALSO
printed the deferred conditional block after the PLAY RECAP:

```text
[ERROR]: A 'when' expression failed: Error while evaluating conditional: 'item' is undefined
Origin: <WORK>/roles/robertdebock.autofs/tasks/main.yml:109:11
```

ansible prepends a block's clause to its children's `when:` LIST, and
`evaluate_conditional` walks that list clause by clause returning False at
the first one. The block's False clause therefore short-circuits the
conditional: the child's own clauses (which raise on the still-unbound
`item`) are never evaluated, so no conditional error exists to display, and
the undefined loop source collapses to the plain conditional skip. krikri's
skip printer handed the loop source to a resolver that probed the child's own
`when:` list on its own, hit the item dereference and displayed that
deferred block.

**Fix.** `resolve_loop_items_or_raise` takes `enclosing_conditional_false`,
set by `print_skipped_looped_task` (the when:-false block's skip printer):
the child's own clauses are not probed at all there, matching real's
short-circuit.

**Fixture.** The role's block and its "Create mountpoints" member copied
verbatim, only wrapped in a localhost play. `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6.
