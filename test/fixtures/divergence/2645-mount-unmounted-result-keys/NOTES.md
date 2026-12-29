# #2645 - state: unmounted drops src/fstype from the result

- Issue: https://github.com/weirdbricks/krikri/issues/2645
- Module: `ansible.posix.mount` (round target ansible.posix 2.1.0, ansible-core 2.21.6)
- Task: `mount: {path: ..., src: /dev/sdz9, fstype: ext4, state: unmounted}`

## What diverged

mount.py's only success exit is `exit_json(changed=changed, **args)`, and args
carries `src`/`fstype` whenever the task passed them - for every state.
krikri suppressed both for `state: unmounted` only, so a registered result from
an unmount task was missing two keys ansible has. Found in the mount review
for this issue.

## Corpus fit

The path is not mounted, so `state: unmounted` only probes the mount table and
the case replays in-process. `fstab: ./fstab` writes inside the case's own
scratch directory. `collections/` + `env.txt` pin ansible.posix 2.1.0.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/2645-mount-unmounted-result-keys`.
