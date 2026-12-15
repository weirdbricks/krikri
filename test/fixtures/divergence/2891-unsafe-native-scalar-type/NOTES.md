# #2891 - `!unsafe` scalars lose their native YAML type

- Issue: https://github.com/weirdbricks/krikri/issues/2891
- Modules: `ansible.builtin.debug`
- Class: behaviour (wrong type reaching every filter/test)

**What diverged.** ansible-core's `construct_yaml_unsafe` re-resolves the
tagged node's implicit tag and constructs the resulting value before tainting
it (`_internal/_yaml/_constructor.py:152-206`), so `!unsafe "true"` is a
`bool` and `!unsafe "1"` an `int`. krikri kept the scalar's text in an
exact-string registry, so `type_debug` said `str str`, `is string` was True,
`b | int` was 0, `b | string` was `true` (not `True`) and `b | to_json` was
`"true"` (not `true`).

**Why.** `UnsafeValues` recorded only the text of each `!unsafe` scalar, and
nothing restored the implicit YAML type it was written as. `UnsafeValues`
now also records the implicit resolution of each tagged scalar (bool / int /
float / null) and every variable read applies it, so filters, tests and
`debug` see the value ansible holds.

**Fixture.** The reporter's own playbook and vars; `expected.out` was
captured from real ansible-core 2.21.6 with `bin/krikri-capture-case`.
