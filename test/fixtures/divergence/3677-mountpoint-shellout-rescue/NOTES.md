# #3677 - `is mount` shells out to mountpoint and rescues errors to false

Issue: https://github.com/weirdbricks/krikri/issues/3677

Ansible's `mount`/`is_mount` test is Python's `os.path.ismount`: it

- lstats the path itself, so a symlink is never a mount point even when it
  targets one (GNU `mountpoint -q` followed the link and returned true);
- compares the path's device/inode against `path/..` in process, with no
  external `mountpoint` binary on PATH.

krikri spawned `mountpoint -q <path>` and rescued any failure to `false`, so a
symlink to `/` reported `True` and a missing binary masked even `/`.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
