# #2645 - state: absent unmounts a mount point its fstab never listed

- Issue: https://github.com/weirdbricks/krikri/issues/2645
- Module: `ansible.posix.mount` (round target ansible.posix 2.1.0, ansible-core 2.21.6)
- Task: `mount: {path: /dev/shm, state: absent}` with a fstab that has no entry
  for it

## What diverged

mount.py's absent branch is gated on the fstab edit:

```python
name, changed = unset_mount(module, args)
if changed and not module.check_mode:
    if ismount(name) or is_bind_mounted(...):
        res, msg = umount(module, name)
```

so a mount point mounted outside fstab is reported `changed: false` and left
alone. krikri unmounted whatever was mounted at the path regardless, which
reported `changed: true` and (on the replay host, unprivileged) failed the
umount instead. Found in the mount review for this issue.

## Corpus fit

`/dev/shm` is a tmpfs mount point on every Linux replay host, and the case's
own empty `./fstab` is what makes it "foreign", so no privileged operation is
needed: ansible short-circuits before any umount. `collections/` + `env.txt` pin
ansible.posix 2.1.0.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/2645-mount-absent-keeps-foreign-mountpoint`.
