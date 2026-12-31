# #3791 - atomic_move: EXDEV fallback writes dest directly instead of temp+rename

- Issue: https://github.com/weirdbricks/krikri/issues/3791
- Seen in: `community.crypto.openssh_keypair` (force-regenerating an existing
  keypair whose `.pub` path is a symlink, with the staging tmpdir on a
  different filesystem from the destination)
- Class: host state - identical stdout, different destination link

**What diverged.** On the EXDEV rename fallback, `BasePlugin#atomic_move`
opened `dest` directly (`File.open(dest, "wb")`) instead of staging a sibling
temp file beside `dest` and renaming it onto `dest` the way
`AnsibleModule.atomic_move` does. Because the direct write follows symlinks,
it overwrote the symlink target and left the symlink in place
(`islnk=True`, `mode=0777`), whereas real replaces the symlink itself with a
regular `0644` file. A mid-copy failure or `ENOSPC` would likewise truncate an
existing destination.

**Fix.** `BasePlugin#atomic_move`'s fallback (`EXDEV` plus the
EPERM/EACCES/ETXTBSY/EBUSY workaround errnos basic.py's rename ladder shares)
now creates a temp file in `dest`'s directory, copies the source into it,
carries the source's mode/owner/group onto it, and renames it onto `dest`;
the source is removed only after that rename lands.

**Fixture.** The failing task adapted to localhost, with a seed task creating
the pre-existing keypair whose `.pub` path is a symlink. `ansible_remote_tmp`
sits on `/dev/shm`, a separate mount from both the capture root (`/tmp`) and
the replay root (`/var/tmp`), so the EXDEV ladder runs in both. The minimal
`collections/` subset is the community.crypto 3.1.1 release, the version
krikri's `collection_runtime_data.cr` pins. `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6.
