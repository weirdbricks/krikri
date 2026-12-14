# #2783 - an empty playbook is 'Empty playbook, nothing to do'

- Issue: https://github.com/weirdbricks/krikri/issues/2783

**What diverged.** ansible-core's loader returns None for an empty (or
comment-only) playbook file and `Playbook._load_playbook_data` special-cases
it BEFORE the list-of-plays check: `[ERROR]: Empty playbook, nothing to do:
<path>` on stderr, no Origin block, parser-error rc=4. krikri mapped the
None document into `A playbook must be a list of plays, got a <class
'NoneType'> instead: ...` plus an empty Origin excerpt. The special case
landed with the import-playbook load refusals; this case pins it.

**Fixture.** A zero-byte `playbook.yml` (the issue's repro is exactly that).
`inventory.ini` keeps real's missing-inventory warning pair out of the
transcript. `expected.out` and `exit_code.txt` (rc=4) are real ansible-core
2.21.6.
