# #3551 - role meta `dependencies:` given as a truthy mapping is still refused

- Issue: https://github.com/weirdbricks/krikri/issues/3551
- Role shape: `subject`, whose `meta/main.yml` has `dependencies: {foo: bar}`
- Reached through a play-level `roles:` entry

**What diverged.** The fix for the accepted empty-mapping case
(`3551-dependencies-empty-mapping`) must not accept a truthy mapping: real
ansible-core 2.21.6 refuses it at load with "Expected role dependencies to be a
list.", rc=4. Its Origin is the meta document's root mapping (`obj=self._ds`),
i.e. line 1 column 1 (`galaxy_info:`), NOT the `dependencies:` line.

**Fixture.** `bin/krikri-capture-case` recorded `expected.out` and
`exit_code.txt` from real ansible-core 2.21.6.
