# #3967 - atomic_move: keep_dest_attrs skips symlink dests

- Issue: https://github.com/weirdbricks/krikri/issues/3967 (split from #3868)
- Module: `community.crypto.openssh_keypair` (community.crypto 3.1.1,
  ansible-core 2.21.6)
- Seen in: minimal repro of audit finding #3868; no real role.

## What diverged and why

`community.crypto.openssh_keypair` with `regenerate: always` writes a new
0600 private key over a dest path that is a symlink to an existing 0644
file. Real's `AnsibleModule.atomic_move(keep_dest_attrs=True)` stats the
dest with `os.stat` and `shutil.copystat`, both of which FOLLOW the symlink,
so the replacement regular file carries the target's 0644 mode (the final
rename still replaces the link itself, #3791). krikri's
`BasePlugin#keep_dest_attrs` skipped symlink dests
(`&& !File.symlink?(dest)`), so the moved file kept the staged 0600 mode:
real `islink=False mode=0644`, krikri `islink=False mode=0600`.

## The fix

`BasePlugin#keep_dest_attrs` no longer skips a symlink dest; it uses
`stat_mode_bits` (`LibC.stat`, following the link) for the FULL st_mode and
`File.info` (also following) for owner/group, matching basic.py's
`os.stat` + `shutil.copystat`. A dangling symlink still makes
`File.exists?` false and is skipped, like `os.path.exists`.

## Case notes

- The playbook runs the issue's failing task, adapted to the scratch work
  directory and with a task creating that directory. The minimal
  `collections/` subset is the community.crypto 3.1.1 release, the version
  krikri's `collection_runtime_data.cr` pins (same subset #3791 ships).
- Like #3792, key.pub is seeded so BOTH destinations exist: on the capture
  scratch (tmpfs) a missing key.pub sends the module down
  `preserved_copy` -> `set_attributes_if_different` -> chattr, which dies
  with ENOTSUP instead of recording the mode bug. Both existing keeps the
  failing task on the `atomic_move` branch the issue hit.
- `expected.out` was captured from real ansible-core 2.21.6 with
  `bin/krikri-capture-case`.
