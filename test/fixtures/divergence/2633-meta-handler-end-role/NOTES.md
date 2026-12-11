# #2633 - `meta: end_role` in a handler is a parse-time refusal

- Issue: https://github.com/weirdbricks/krikri/issues/2633
- Module: `ansible.builtin.meta` (as a handler)
- Class: missing parse-time check, wrong exit path

**What diverged.** Ansible refuses `end_role` while the handler list is
loaded (helpers.py's `load_list_of_tasks`, use_handlers branch): no play
output at all, `[ERROR]: Cannot execute 'end_role' from a handler`,
`Origin: <unknown>`, the handler's own repr (`HANDLER: <name>`), rc 4.
krikri neither noticed at load time nor at run time (a handler nothing
notified simply recorded the handler and ran the play, rc 0; if it HAD
been notified it crashed on the `_meta` plugin binary).

**Fixture.** See `2633-meta-handler-actions/NOTES.md` for the provenance.
The handler is deliberately notified by nothing that runs before the
refusal - real never gets that far - so the transcript is the two-line
error block alone.
