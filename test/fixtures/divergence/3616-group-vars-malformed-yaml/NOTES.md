# #3616 - malformed group_vars YAML downgraded to inventory warning

- Issue: https://github.com/weirdbricks/krikri/issues/3616
- Area: group_vars/host_vars loading

**What diverged.** An unparseable `group_vars/all.yml` bubbled out of
`parse_sources` into krikri-playbook's inventory rescue and became an
`Unable to parse ... as an inventory source` warning with an empty run. Real
loads the file for the play's host and fails with
`[ERROR]: YAML parsing failed: While parsing a flow node did not find
expected node content.` after the PLAY banner, exit 4. Malformed vars files
now use the same deferred per-host error path (while `parse_sources`'
direct API still raises the path-bearing `Invalid YAML in ...` error).

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
