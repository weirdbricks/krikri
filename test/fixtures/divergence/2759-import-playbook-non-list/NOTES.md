# #2759 - import_playbook load refusals swallowed (non-list child)

- Issue: https://github.com/weirdbricks/krikri/issues/2759

**What diverged.** A child playbook whose document is a mapping is real's
`[ERROR]: A playbook must be a list of plays, got a <class
'..._AnsibleTaggedDict'> instead: <path>` with the document's 1:1 Origin
and excerpt, rc=4. krikri kept the message in a per-import warning but
dropped the Origin/excerpt and printed the generic block.

**Fixture.** `sub/child.yml` is `foo: bar`. `expected.out` and
`exit_code.txt` (rc=4) are from real ansible-core 2.21.6.
