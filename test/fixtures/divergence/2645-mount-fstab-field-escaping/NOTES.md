# #2645 - mount does not escape fstab fields

- Issue: https://github.com/weirdbricks/krikri/issues/2645
- Module: `ansible.posix.mount` (round target ansible.posix 2.1.0, ansible-core 2.21.6)
- Task: `mount: {path: "<dir with a space>", src: tmpfs, fstype: tmpfs, state: present}`

## What diverged

mount.py's `_escape_fstab()` escapes backslash, space and ampersand (`\134`,
`\040`, `\046`) in every field before it is written to or compared against the
fstab, because fstab is whitespace-separated. krikri wrote the raw value, so a
mount point whose name contains a space produced

    tmpfs /mnt/a b tmpfs defaults 0 0      (krikri)

instead of

    tmpfs /mnt/a\040b tmpfs defaults 0 0   (ansible)

and the same gap meant an existing escaped line never matched on a re-run.
Found in the mount review for this issue (the round row it was filed on is a
different, already-fixed divergence - see the issue thread).

## Corpus fit

`state: present` only edits the fstab, so the case replays in-process; `fstab:
./fstab` writes inside the case's own scratch directory instead of
/etc/fstab. `collections/` + `env.txt` pin ansible.posix 2.1.0 (the release the
round resolved) because its mount.py passes `warnings` to `exit_json`, which
is what the two `[DEPRECATION WARNING]` families in the transcript come from.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/2645-mount-fstab-field-escaping`.
