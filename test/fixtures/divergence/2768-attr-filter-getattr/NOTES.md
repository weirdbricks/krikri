# #2768 - attr filter resolves mapping items where real uses getattr

- Issue: https://github.com/weirdbricks/krikri/issues/2768

**What diverged.** `ansible.builtin.attr` is Jinja's `attr` filter, which is
Python's `getattr`: it walks the operand's ATTRIBUTES and never falls back to
its items. krikri's registered filter resolved a mapping operand like
`map(attribute=)`, so the issue's
`{{ {'a': {'b': 1}} | attr('a') | attr('b') }}` answered `undefined` and the
chain silently succeeded, where real 2.21.6 fails the task with
`object of type 'dict' has no attribute 'a'`.

**Fixture.** The issue's dict chain, the per-type miss wording for list, str
and int (a list miss must say `list`, and `attr('first')` on a string is a
miss because `first` is a Jinja lookup invention, not a `str` attribute), and
the attributes getattr really does find: a dict's methods when they are
called, and int's `real`/`imag`/`numerator` data attributes, which are
values. The last task pins the miss through the `.j2` path, which real
reports without the `Finalization of task args` wrapper.

A miss is a strict marker carrying getattr's message, so the control with
`| default(...)` and `is defined` still answers without consuming it. An
undefined OPERAND or NAME is the same marker, not an immediate failure: real
reports `attr(missing)` and `missing | attr('x')` only when the result is
consumed, which the second control task pins.

**Residual.** Rendering a bound method directly, as in
`{{ {'a': 1} | attr('items') }}`, fails in both engines but krikri's wording
differs: real fails with `Type 'method' is unsupported for variable
storage.`, krikri with its JSON-conversion error. The callable that real
hands back is what this fix returns, which is why only the called form is
pinned.

**Capture note.** `env.txt` pins `PYTHONWARNINGS=ignore` for this box's
capture-machine cryptography warning (ansible's own `_ssh_agent` import), and
the box's only `ansible-playbook` is `/usr/local/bin`, so the capture ran
with `ANSIBLE_PLAYBOOK_BIN` pointing at it.

`expected.out` is real ansible-core 2.21.6.
