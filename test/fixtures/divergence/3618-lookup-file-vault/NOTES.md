# #3618 - lookup('file') returned raw vault ciphertext

- Issue: https://github.com/weirdbricks/krikri/issues/3618
- Class: tier 1 behaviour (wrong result/error)

**What diverged.** `lookup('file', 'secret.txt')` on a vault-encrypted file returned the `$ANSIBLE_VAULT` ciphertext instead of decrypting through the configured vault secrets, and with no secret configured did not fail with `Unable to access the file 'secret.txt': Attempting to decrypt but no vault secrets found.` and the file Origin.
**Repro origin.** `/tmp/audit-lookups/file-vault`.

`expected.out` was captured with `bin/krikri-capture-case` from real ansible-core 2.21.6.
