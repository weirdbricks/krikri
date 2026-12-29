# #3616 - non-mapping group_vars file silently ignored

- Issue: https://github.com/weirdbricks/krikri/issues/3616
- Area: group_vars/host_vars loading

**What diverged.** A `group_vars/all.yml` whose YAML root is a list was
parsed as no vars and ignored. Real's `host_group_vars` combines the file
with `combine_vars`, which refuses a non-mapping root after the PLAY banner
with `[ERROR]: Could not process '<path>': failed to combine variables,
expected dicts but got a 'dict' and a '_AnsibleTaggedList'.` and exit 4. The
vars-file loader now records that refusal per host and the play loop reports
it at the same point; empty/falsy roots are still ignored like real's
`if new_data:`.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
