# #3614 - synchronize rejected empty-string dest with the null-src/dest error

- Issue: https://github.com/weirdbricks/krikri/issues/3614
- Class: action-plugin parameter handling (None vs empty string)

**What diverged.** SynchronizeActionPlugin treated `dest: ""` as missing and
returned `synchronize requires both src and dest parameters are set`. Real's
action only tests `src is None or dest is None`; an empty string goes through
`_get_absolute_path` (resolving to the playbook directory) and rsync then
fails on the missing src with rc 23.

**Fixture.** Minimal localhost task with a guaranteed-missing source; the rsync
cmd names the scratch playbook directory (normalized to `<WORK>`).
`ANSIBLE_DEPRECATION_WARNINGS=False` isolates the separate ansible.posix
collection-release deprecation trailer.
