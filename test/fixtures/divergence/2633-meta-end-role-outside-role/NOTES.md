# #2633 - `meta: end_role` outside a role: parse-time block and ordering

- Issue: https://github.com/weirdbricks/krikri/issues/2633
- Module: `ansible.builtin.meta`
- Class: output gap (ordering, Origin block, object repr)

**What diverged.** Real rejects a play-level `end_role` while the play's
task list loads: no `PLAY` banner, no other output, and on STDERR the
`[ERROR]` line, `Origin: <unknown>` and the task's own repr
(`TASK: meta (end_role)`), rc 4. krikri ran the check at play-run time:
it printed the `PLAY [...]` banner first, wrote the `[ERROR]` line to
STDOUT, and omitted both the Origin line and the repr.

**Fixture.** See `2633-meta-handler-actions/NOTES.md` for the provenance.
