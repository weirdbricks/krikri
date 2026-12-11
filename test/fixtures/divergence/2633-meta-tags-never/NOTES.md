# #2633 - `tags:` on a `meta:` task is honored

- Issue: https://github.com/weirdbricks/krikri/issues/2633
- Module: `ansible.builtin.meta`
- Class: behavioral divergence (a `tags: never` task ran)

**What diverged.** Real's play iterator applies tag selection before the
strategy's meta dispatch, so `meta: end_host` with `tags: never` prints no
banner and does not run on an ordinary invocation - the play continues.
krikri's meta parse path never copied `tags:` onto the task, so TagFilter
saw an untagged task and RAN the end_host: the play stopped for the host,
the following debug never ran, and its banner appeared.

**Fixture.** See `2633-meta-handler-actions/NOTES.md` for the provenance.
`--tags` selection is the mirror image of the same bug (`--tags <the
task's own tag>` used to exclude such a meta); `never` is the destructive
half, so it is the one pinned here, and the plain playbook text is what
the review's sweep used.
