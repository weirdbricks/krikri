# #2645 - mount leaves a 4/5-column fstab line un-normalised

- Issue: https://github.com/weirdbricks/krikri/issues/2645
- Module: `ansible.posix.mount` (round target ansible.posix 2.1.0, ansible-core 2.21.6)
- Task: `mount: {path: ..., src: tmpfs, fstype: tmpfs, state: present}` against
  an existing `tmpfs <path> tmpfs defaults` line (four columns)

## What diverged

mount.py seeds `ld['dump']`/`ld['passno']` with the int `0` and only replaces
them from the line's own columns, so on a 4- or 5-column line they stay ints
and never equal the string args - the line always counts as changed and is
rewritten with all six columns (`defaults 0 0`). krikri padded the missing
columns with `"0"` and reported `changed: false`, leaving the fstab line
short. Found in the mount review for this issue.

## Corpus fit

`state: present` only edits the fstab, so the case replays in-process; `fstab:
./fstab` writes inside the case's own scratch directory. `collections/` +
`env.txt` pin ansible.posix 2.1.0 (the release the round resolved).

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/2645-mount-short-fstab-line`.
