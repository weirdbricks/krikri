# #2633 - the -v dump of a skipped `meta:` task carries "changed": false

- Issue: https://github.com/weirdbricks/krikri/issues/2633
- Module: `ansible.builtin.meta`
- Class: output gap (result key missing under -v)

**What diverged.** A `when:`-false meta task's `skipping:` line at -v is
the whole cleaned result: `{"changed": false, "msg": ..., "skip_reason":
...}`. krikri built that dump by hand and left `"changed"` out, so every
-verbose run of a skipped meta (in any role, on any host) differed.
`flags.txt` is `-v`, the only verbosity whose transcript is portable
(real's -vv runs start with a version banner carrying this machine's
ansible install path and python version).

**Fixture.** See `2633-meta-handler-actions/NOTES.md` for the provenance.
end_host is included beside clear_facts because its `msg` is the one that
uniquely carries the lowercase "evaluated to false" sentence, so the case
would catch a rewrite that regenerates the pair from the skip_reason.
