# #2771 - core filter failure wording diverges

- Issue: https://github.com/weirdbricks/krikri/issues/2771

**What diverged.** The filter-plugin wrapper itself (issue #2731) was already
in place; the text INSIDE it, and for three of the five filters the wrapper
itself, still carried krikri's own phrasing instead of ansible-core 2.21.6's:

- `hash` reported `hash: unsupported algorithm 'nope'`; real reports
  hashlib's own `unsupported hash type nope`, and because that ValueError is
  raised inside the plugin, Display chains it as an extra Origin-less stanza
  behind a params stanza that keeps only the wrapper sentence.
- `strftime` reported `strftime: Invalid value for epoch value (%Y)`; real
  reports `Invalid value for epoch value (%Y)` with the same extra chained
  stanza.
- `ternary` lost the wrapper entirely and omitted the argument name:
  `line 0: ternary() missing 1 required positional argument` instead of
  `The filter plugin 'ansible.builtin.ternary' failed: ternary() missing 1
  required positional argument: 'false_val'`.
- `join` was already right in a task argument, but a `.j2` render reported the
  engine's `line 0: Nil object is not iterable` rather than
  `The filter plugin 'ansible.builtin.join' failed: 'NoneType' object is not
  iterable`.
- `mandatory(msg='custom')` parsed the keyword spelling as positional text
  and reported `msg='custom'`; real reports the argument's value, `custom`.

**Fixture.** One task per issue row (all `ignore_errors: true` so every shape
is recorded) plus the `.j2` variant for the three whose template-file wrapper
differs. `expected.out` is real ansible-core 2.21.6; `env.txt` drops this
box's per-run CryptographyDeprecationWarning, which is capture noise.
