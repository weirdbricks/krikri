# #2555 - copy's unresolvable owner/group failure keeps `path` before the stat block

- Issue: https://github.com/weirdbricks/krikri/issues/2555
- Module: `ansible.builtin.copy`
- Class: result shape (key order of a registered failure)

## What diverged

`set_owner_if_different`/`set_group_if_different` answer an unresolvable
name with `fail_json(path=..., msg=...)`; `_return_formatted`'s
`add_path_info` then appends uid/gid/owner/group/mode/state/size (and the
copy action's injected checksum). The registered dict therefore reads
`... msg, diff, path, uid, gid, ..., size, checksum`. krikri appended the
stat block first and `path` after it:

```
real  : ..., "diff": [], "path": "/x/owned.txt", "uid": 1000, ..., "size": 5, "checksum": ...
krikri: ..., "diff": [], "uid": 1000, ..., "size": 5, "path": "/x/owned.txt", "checksum": ...
```

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
