# #2645 - state: absent leaves the mount point directory behind

- Issue: https://github.com/weirdbricks/krikri/issues/2645
- Module: `ansible.posix.mount` (round target ansible.posix 2.1.0, ansible-core 2.21.6)
- Task: `mount: {path: <dir>, state: absent}` with the directory and its fstab
  entry present

## What diverged

Once `unset_mount()` drops the fstab line, mount.py's absent branch also
removes the mount point directory:

```python
if os.path.exists(name):
    try:
        os.rmdir(name)
```

krikri removed the fstab line and unmounted, but never removed the directory,
so the next task saw it still there (a role doing "unmount and clean up" then
fails its own `file: state=absent`-free expectation). Found in the mount
review for this issue.

## Corpus fit

Nothing is mounted here, so the whole flow replays in-process; `fstab:
./fstab` and the mount point both live in the case's own scratch directory.
`collections/` + `env.txt` pin ansible.posix 2.1.0.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/2645-mount-absent-removes-mountpoint`.
