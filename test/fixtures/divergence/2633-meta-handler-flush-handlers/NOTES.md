# #2633 - `meta: flush_handlers` inside a handler aborts the run

- Issue: https://github.com/weirdbricks/krikri/issues/2633
- Module: `ansible.builtin.meta` (as a handler)
- Class: wrong failure shape / krikri crash

**What diverged.** Real's flush branch raises
`AnsibleError('flush_handlers cannot be used as a handler')` when the
host's iterator state is already HANDLERS: the bare `[ERROR]` line on
STDERR (no Origin block, no recap), rc 1. krikri crashed with
`Unhandled exception: Plugin binary not found: _meta` instead.

**Fixture.** See `2633-meta-handler-actions/NOTES.md` for the provenance
(the issue has no repro; the shape comes from the review's live sweep
against ansible-core 2.21.6).
