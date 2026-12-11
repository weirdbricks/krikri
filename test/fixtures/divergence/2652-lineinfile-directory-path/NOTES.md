# #2652 - lineinfile on a `path:` that is a directory

- Issue: https://github.com/weirdbricks/krikri/issues/2652
- Module: `ansible.builtin.lineinfile`
- Class: output gap (wrong failure point, message and `rc`)

## What diverged

`lineinfile.py` checks `os.path.isdir(b_path)` after its argument_spec is
validated and its empty-regexp/search_string warning queued, but BEFORE either
state branch runs its own required-argument checks:

```python
    if '' in [regexp, search_string]:
        module.warn(...)
    b_path = to_bytes(path, ...)
    if os.path.isdir(b_path):
        module.fail_json(rc=256, msg='Path %s is a directory !' % path)
```

So a directory always fails with `Path <path> is a directory !` (`rc: 256`),
even for a present task with no `line:` and for an absent task with nothing to
remove. krikri ran its own state-branch validation first (answering
`line is required with state=present` / `one of line, search_string, or
regexp is required with state=absent`) and, when a task got past it, crashed
on the read with `Plugin execution failed: read (<dir>): Is a directory` and
no `rc` at all.

The empty-regexp warning ordering is pinned too: real queues it before the
isdir failure, so the failure result carries it in `warnings`.

## Fixture

The round's own lineinfile row was the `meta: noop` warning of issue #1003
(fixed in 0.9.2524) and replays byte-identically on current main; this shape
comes from issue #2652's parity review, A/B'd against real ansible-core 2.21.6
on this box. `dir/` exists only so the case has a directory to point `path:`
at.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
