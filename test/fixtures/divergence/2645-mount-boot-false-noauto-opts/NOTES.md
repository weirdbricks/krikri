# #2645 - mount de-duplicates the `noauto` that boot: false appends

- Issue: https://github.com/weirdbricks/krikri/issues/2645
- Module: `ansible.posix.mount` (round target ansible.posix 2.1.0, ansible-core 2.21.6)
- Task: `mount: {path: ..., src: tmpfs, fstype: tmpfs, opts: noauto, boot: false, state: present}`

## What diverged

mount.py splits args['opts'], appends `noauto` and rejoins with no duplicate
check, so `opts: noauto` + `boot: false` really does produce `noauto,noauto`
in both the fstab line and the returned `opts`. krikri skipped the append when
the option was already there, so both differed. Found in the mount review for
this issue.

## Corpus fit

`state: present` only edits the fstab, so the case replays in-process; `fstab:
./fstab` writes inside the case's own scratch directory. `collections/` +
`env.txt` pin ansible.posix 2.1.0 (the release the round resolved).

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/2645-mount-boot-false-noauto-opts`.
