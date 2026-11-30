Issue: https://github.com/weirdbricks/krikri/issues/2110

Role: grzegorznowak.nvm_node (rocky), round 1796067942, cold and warm.

The role's `_symlink.yml` loops over a `find` result and the two `file:` tasks
print every per-file dict they receive. Real ansible's find dict ends at
`blocks`/`disk_usage_bytes` for a symlink; krikri appended `lnk_target` and
`lnk_source` (only the stat module emits those). The `node` entry's
`blocks`/`disk_usage_bytes` also differed (67992 vs 68000), but that is the
file's own allocation on the two hosts, not a krikri computation: both engines
pass `st_blocks` through verbatim.

Capture notes: the role's two `file:` tasks are guarded by
`nvm_link_global == "yes"` and would delete/relink `/usr/bin/*`, so the case
seeds the same nvm bin layout (one real binary plus the `npm` symlink nvm
installs) and reports the same per-file dict projection the loop printed. The
dict's atime/mtime/ctime/inode/dev move on every run, so the case pins the
part that diverged instead: the symlink entry's key order and whether the two
link fields exist. Before the fix krikri's key list carried
`,lnk_target,lnk_source` and both values instead of `ABSENT`.
