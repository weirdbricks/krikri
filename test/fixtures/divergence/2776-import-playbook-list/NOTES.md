# #2776 - a list import_playbook value is PlaybookInclude's field error

- Issue: https://github.com/weirdbricks/krikri/issues/2776

**What diverged.** real builds the entry as a PlaybookInclude, whose
Base.validate refuses a list value for the `isa='string'` field with "The
field 'import_playbook' is supposed to be a string type, however the
incoming data structure is a <class '..._AnsibleTaggedList'>", the
Origin at the value, rc=4. krikri only accepted string values, so the
entry fell through to play parsing and was reported as "'import_playbook'
is not a valid attribute for a Play".

**Fixture.** `- import_playbook: [a, b]`. `expected.out` and
`exit_code.txt` (rc=4) are real ansible-core 2.21.6.
