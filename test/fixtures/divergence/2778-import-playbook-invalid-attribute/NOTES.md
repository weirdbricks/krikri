# #2778 - import_playbook validates PlaybookInclude's attribute allow-list

- Issue: https://github.com/weirdbricks/krikri/issues/2778

**What diverged.** real validates the entry's keys against
PlaybookInclude's FieldAttribute set (import_playbook, vars, tags, when
plus the Base fields) at load, so `hosts:` beside an import line is
refused with "'hosts' is not a valid attribute for a PlaybookInclude",
the Origin at the key, rc=4 (normal run and `--syntax-check` alike).
krikri read only `vars:` and ran the import, exit 0.

**Fixture.** An import entry carrying `hosts: local`. `expected.out` and
`exit_code.txt` (rc=4) are real ansible-core 2.21.6.
