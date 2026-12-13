# #2759 - import_playbook load refusals swallowed (vault child, no secret)

- Issue: https://github.com/weirdbricks/krikri/issues/2759

**What diverged.** A vault-encrypted child and no vault secret is real's
`[ERROR]: Attempting to decrypt but no vault secrets found.` plus
`Origin: <child>`, rc=1. krikri printed its own "This content is
vault-encrypted, but no vault password ..." warning plus the generic
block at rc=4.

**Fixture.** `sub/child.yml` starts with the vault header and no secret
is supplied. `expected.out` and `exit_code.txt` (rc=1) are from real
ansible-core 2.21.6.
