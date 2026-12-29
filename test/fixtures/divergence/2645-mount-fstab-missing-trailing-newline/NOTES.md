# #2645 - mount glues a new fstab entry onto an unterminated last line

- Issue: https://github.com/weirdbricks/krikri/issues/2645
- Module: `ansible.posix.mount` (round target ansible.posix 2.1.0, ansible-core 2.21.6)
- Task: `mount: {path: ..., src: tmpfs, fstype: tmpfs, state: present}` against
  an fstab whose last line has no trailing newline

## What diverged

mount.py's `_set_mount_save_old()` appends `\n` to every line it reads that
lacks one, for both the file it writes back and the `old_lines` backup it
restores on a failed mount. krikri kept the lines byte-for-byte, so appending
a new entry after an unterminated last line produced one glued line
(`tmpfs /mnt/first tmpfs defaults 0 0tmpfs /mnt/second ...`) instead of two,
and the existing entry was destroyed. Found in the mount review for this
issue.

## Corpus fit

`state: present` only edits the fstab, so the case replays in-process; `fstab:
./fstab` writes inside the case's own scratch directory. `collections/` +
`env.txt` pin ansible.posix 2.1.0 (the release the round resolved).

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/2645-mount-fstab-missing-trailing-newline`.
