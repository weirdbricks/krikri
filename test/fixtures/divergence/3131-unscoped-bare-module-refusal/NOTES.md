# #3131 - bare module name from an unscoped collection refuses the playbook at load

- Issue: https://github.com/weirdbricks/krikri/issues/3131
- Modules: `community.general.btrfs_subvolume` (written bare)
- Class: behaviour (module-name resolution / playbook-load refusal)

**What diverged.** Real's plugin loader (`_find_plugin_legacy`) searches
legacy library paths and then only tries `ansible.builtin.<name>` routing; it
never scans unscoped collections for a bare module name. `btrfs_subvolume` is
shipped by community.general, so real ansible-core 2.21.6 refuses the whole
playbook at load (rc=4, zero PLAY output, the couldn't-resolve line with the
task's Origin). krikri treated any leaf shipped by a captured collection as
resolved and ran the play, skipping the task as unimplemented.

**Why.** `CollectionIndex.bare_resolution` no longer consults the union of
captured collections' `plugins/modules/` leaves. Bare names resolve only as
ansible-core builtins, through `ansible_builtin_runtime.yml` redirects, or
through the task's/role's explicit `collections:` scope and local
`library/` sources. A bare name with an explicit
`collections: [community.general]` scope still resolves as real does.

**Fixture.** The reporter's own failing task adapted to localhost;
`expected.out` and `exit_code.txt` were captured from real ansible-core 2.21.6
with `bin/krikri-capture-case`.
