# #2777 - two import_playbook spellings on one entry are refused

- Issue: https://github.com/weirdbricks/krikri/issues/2777

**What diverged.** real's PlaybookInclude.preprocess_data collects every
`C._ACTION_IMPORT_PLAYBOOK` spelling present on the entry and refuses
more than one with "Found conflicting import_playbook actions:
ansible.builtin.import_playbook, import_playbook" (the list is sorted), a
plain AnsibleError with no Origin and rc=1. krikri silently took the
first spelling it found.

**Fixture.** A bare `import_playbook:` and an
`ansible.builtin.import_playbook:` key on the same entry. `expected.out`
and `exit_code.txt` (rc=1) are real ansible-core 2.21.6.
