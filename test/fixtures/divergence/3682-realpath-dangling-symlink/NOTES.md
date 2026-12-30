# #3682 - realpath resolves a dangling symlink

- Issue: https://github.com/weirdbricks/krikri/issues/3682
- Filter: `realpath` (`FilterCore.realpath`)

Real's `realpath` is `os.path.realpath` (non-strict): it follows a symlink
even when the link's target does not exist, so a dangling link resolves to
its target. krikri walked the longest `File.exists?` prefix, and `File.exists?`
follows symlinks (false for a dangling one), so it left the link name in
place instead of resolving to `/nonexistent_target/foo`.

The fix resolves the path component by component, reading symlinks with
`File.symlink?`/`File.readlink` (lstat, so dangling links are still seen)
and walking the remaining tail lexically.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`; krikri output is never used as the recording.
