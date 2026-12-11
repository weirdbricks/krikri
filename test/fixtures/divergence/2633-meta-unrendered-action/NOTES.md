# #2633 - a `meta:` action is reported as written, never templated

- Issue: https://github.com/weirdbricks/krikri/issues/2633
- Module: `ansible.builtin.meta`
- Class: invalid-meta wording (quoting/rendering of the offending value)

**What diverged.** Real reads the action from the task's `_raw_params`
exactly as written (task.py's `_get_meta`, "meta currently does not
support being templated, so we can cheat"), so a `{{ var }}` value is
reported back verbatim: `[ERROR]: invalid meta action requested: {{ kpg_
meta_action }}`. krikri's parse_kv mirror briefly shell-quoted the
token it rebuilt (`'{{ kpg_meta_action }}'`); this case pins the verbatim
text. `ignore_errors:` cannot save it - the raise happens in the strategy
before any result exists, so the play stops with rc 1.

**Fixture.** See `2633-meta-handler-actions/NOTES.md` for the provenance.
