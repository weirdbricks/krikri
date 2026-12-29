# #3617 - password auth with strict host keys is a FAILED controller error

- Issue: https://github.com/weirdbricks/krikri/issues/3617
- Class: auth/unreachable result shape

**What diverged.** ansible-core's ssh.py `_bare_run` checks for a
configured connection password plus host-key checking enabled and an ssh
stderr carrying `Host key verification failed` (or the askpass tty
message), and raises
`AnsibleError("Using a SSH password instead of a key is not possible
because Host Key checking is enabled. Please add this host's fingerprint
to your known_hosts file to manage this host.")` - a FAILED task (exit 2,
recap failed=1). krikri booked the 255 as UNREACHABLE. The stub emits the
host-key failure text.
