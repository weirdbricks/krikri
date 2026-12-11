# #2633 - a `meta:` free-form value carrying k=v pairs

- Issue: https://github.com/weirdbricks/krikri/issues/2633
- Module: `ansible.builtin.meta`
- Class: wrong action parsing (krikri aborted, real ran the action)

**What diverged.** `meta` is not one of ansible's FREEFORM_ACTIONS, so
mod_args parses its value with `parse_kv(check_raw=False)`: tokens with an
unescaped `=` become task arguments and `_raw_params` is what remains.
`meta: clear_facts foo=bar` therefore RUNS clear_facts (real prints only
the banner), `meta: noop foo=bar baz=qux` runs noop, and `meta: foo=bar`
leaves no raw text at all - the invalid-meta abort naming `None`. krikri
took the whole string as the action name and aborted every time
(`invalid meta action requested: clear_facts foo=bar`).

**Fixture.** See `2633-meta-handler-actions/NOTES.md` for the provenance.
The last task pins the `None` shape, which is where real's transcript ends
(rc 1, so nothing after it runs - `ignore_errors:` does not apply to a
strategy-time raise).
