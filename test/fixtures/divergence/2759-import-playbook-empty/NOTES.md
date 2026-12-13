# #2759 - import_playbook load refusals swallowed (empty child)

- Issue: https://github.com/weirdbricks/krikri/issues/2759

**What diverged.** A zero-byte imported playbook is real's
`[ERROR]: Empty playbook, nothing to do: <path>`, no Origin, rc=4.
krikri reported it as a non-list `NoneType` warning plus the generic
block.

**Fixture.** `sub/child.yml` is empty. `expected.out` and
`exit_code.txt` (rc=4) are from real ansible-core 2.21.6.
