# #2579 - ansible.builtin.user: generate_ssh_key check-mode result fields

- Issue: https://github.com/weirdbricks/krikri/issues/2579

**What diverged.** In check mode real still reports `ssh_fingerprint`
(the empty string when the private key file does not exist, because
ssh_key_fingerprint's `err.strip()` is empty), `ssh_key_file` and
`ssh_public_key` (null). krikri's check-mode branch returned the bare
changed result.

The key path is absolute under the scratch directory (a relative one
resolves against root's home), and check mode performs no writes.
