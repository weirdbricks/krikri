# #3962: copy validate creates a new file with the staging group in a setgid dir

Issue: https://github.com/weirdbricks/krikri/issues/3962

`copy` with `validate:` stages its temp under `Dir.tempdir`, so the moved
inode carries the process group (the staging directory's group) instead of
the destination directory's group. basic.py's `atomic_move` creating block
chowns a new destination to the destination directory's gid when that
directory has `S_ISGID` set (else the process egid), swallowing EPERM.

The playbook creates the setgid destination directory with group `sudo`
(the running user's supplementary group) and asserts the new file's gid
matches the directory's, so the case does not depend on a hard-coded gid.
