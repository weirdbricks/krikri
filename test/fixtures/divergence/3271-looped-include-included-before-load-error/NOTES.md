# #3271 - looped include_tasks: prints a later item's load error before an earlier item's included: line

- Issue: https://github.com/weirdbricks/krikri/issues/3271
- Role: fdupont_redhat.ims_premigration_rhel
- Class: output ordering (included: line emitted after the load error block)

**What diverged.** The role's `tasks/main.yml` loops `include_tasks:` over
`force_nic_name.yml` and `install_qemu_agent.yml`; the second file's first task
is the tombstoned `community.general.rhn_register`, so loading it fails. Real
Ansible processes the loop's include results in order: it fires the earlier
item's `v2_playbook_on_include` callback before attempting the failing load, so
`included: .../force_nic_name.yml for testhost => (item=force_nic_name.yml)`
prints ahead of the `[ERROR]` block. krikri's looped multi-host path buffered
every item's `included:` line until after all hosts loaded, putting the error
block first.

**Fixture.** The role's own looped `include_tasks:` statement and its two task
files (the failing file trimmed to the block holding `rhn_register`), adapted to
run against localhost. `envcoll` carries the community.general 12.5.0
`meta/runtime.yml` tombstone the loader reads.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`, from this directory.
