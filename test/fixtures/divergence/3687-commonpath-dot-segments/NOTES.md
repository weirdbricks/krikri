# 3687 - commonpath does not drop '.' path segments

- Issue: https://github.com/weirdbricks/krikri/issues/3687
- Class: FilterCore path helper parity (commonpath)

## What diverged

`FilterCore.commonpath` split paths and rejected only empty segments, so
`['/a/b', '/a/./b']` returned `/a` instead of `/a/b`. Python's
`posixpath.commonpath` drops both empty and `.` components before comparing
segments.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
