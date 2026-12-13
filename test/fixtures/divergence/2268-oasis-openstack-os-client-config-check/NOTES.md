# oasis_roles.molecule_openstack_ci: os_client_config in check mode

- issue: #2268
- role: oasis_roles.molecule_openstack_ci (round `logs___1796285138/oasis_roles_molecule_openstack_ci`)
- phase: check (`--check`)
- task: `Look for the configured cloud to be returned`
- divergence: krikri's transcript carried an extra
  `Task 'Look for the configured cloud to be returned' uses unimplemented
  plugin: os_client_config` line after the recap and the run exited 4 where
  real exited 2. The task line, the `skipping:` result and the recap counters
  already matched.

## What diverged

The role's `os_client_config:` task is the legacy bare spelling of
`openstack.cloud.config`: ansible-core 2.21.6's own builtin runtime table
redirects it there, and real's loader follows that redirect before running
anything. `config.py` is the one module in openstack.cloud 2.4.1 built on a
plain `AnsibleModule` - every other one extends `OpenStackModule`, which passes
`supports_check_mode=True` - so under `--check` real answers it with the plain
`remote module (os_client_config) does not support check mode` skip (visible
with `-v`) and does no work at all.

krikri ports no openstack.cloud module, so the same task took the
unavailable-module skip, which prints exactly the same `skipping:` line, but
the skip also registered the module in `reachable_unavailable_modules`: the run
ended with the extra `uses unimplemented plugin` line and exit 4 for work real
never did either.

The fix extends the #1647/#1744 check-mode exception to the module real's
redirect chain ends at (`openstack.cloud.config`), so both the legacy bare
`os_client_config` spelling and the FQCN stay silent under `--check`. Outside
`--check` the exit-4 accounting is unchanged.

## Case adaptations

- `playbook.yml` carries the task verbatim from the role's
  `tasks/create.yml:1`, with only the play itself adapted to localhost (the
  round's testhost was reached over ssh and ran the role as root; this task
  needs no root, and under `--check` neither engine runs it) and the role's
  default cloud name defined inline so the case needs no galaxy install.
- The round's exit-code half (real 2 from the role's own later `set_fact`
  failing on an undefined `openstack` variable, krikri 4 from the phantom
  report) is checked by
  `test/integration/unavailable_module_report_test.cr`, which needs the
  minimum the corpus cannot show; the transcript captured here is the
  `uses unimplemented plugin` line the issue's diff names.
- `expected.out` is a real ansible-core 2.21.6 transcript captured with
  `bin/krikri-capture-case` (exit 0, the task skipped and nothing else).
