# #3614 - synchronize src: null silently synced the playbook directory

- Issue: https://github.com/weirdbricks/krikri/issues/3614
- Class: action-plugin parameter handling (null vs empty string)

**What diverged.** The executor rewrote `src: null` to `""` and then resolved the
empty relative path to the playbook directory before SynchronizeActionPlugin
ran, so krikri actually ran rsync and copied the playbook tree. Real's action
plugin checks `src is None or dest is None` first and fails with
`synchronize requires both src and dest parameters are set`.

**Fixture.** Minimal localhost task. `ANSIBLE_DEPRECATION_WARNINGS=False` in
`env.txt` keeps out the separate ansible.posix 2.1-vs-2.2 collection-release
deprecation trailer.
