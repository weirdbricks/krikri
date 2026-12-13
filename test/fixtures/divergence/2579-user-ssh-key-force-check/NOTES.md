# #2579 - ansible.builtin.user: force-overwrite warnings in check mode

- Issue: https://github.com/weirdbricks/krikri/issues/2579

**What diverged.** `ssh_key_gen` warns `Overwriting existing ssh key
private file "..."` / `... public file "..."` for each existing file and
`os.unlink()`s the public key before the check-mode guard, so a
check-mode `force: true` run still deletes the `.pub`. krikri emitted no
warning, kept the file, and omitted the ssh_key_* result fields.

A stub `ssh-keygen` (PATH pinned to the case's stubbin first) answers
`-l` with a fixed fingerprint so the recorded value is host-independent;
the invalid key files are the case's own.
