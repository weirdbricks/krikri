# opentelekomcloud.keypair: Create KeyPair skipped where real fails on openstacksdk

- issue: https://github.com/weirdbricks/krikri/issues/2401
- role: opentelekomcloud.keypair (round `logs___1796538363/opentelekomcloud_keypair`)
- phase: cold + warm (`ansible-playbook` vs `krikri-playbook`)
- task: `Create KeyPair`, `roles/opentelekomcloud.keypair/tasks/main.yml:4` - a
  bare `os_keypair:` inside the role's first block
- divergence: exit code (ansible 2, krikri 4), block count (5 vs 8), the
  block's other tasks printed as `skipping:` in krikri where real's failing
  task halted the host, the PLAY RECAP counters (`failed=1` vs `skipped=4`)
  and krikri's extra `Task 'Create KeyPair' uses unimplemented plugin:
  os_keypair` line

## What diverged

`os_keypair` is ansible-core's legacy bare spelling for
`openstack.cloud.keypair` (its builtin runtime redirects it), and every module
in that collection connects through the collection's `OpenStackModule`, whose
`__init__` asks the module_utils for the SDK and fails the task with
`openstacksdk is required for this module` when the target's Python cannot
import it - before any OpenStack work. krikri ports none of the collection's
modules, so the task took the unavailable-module skip: the rest of the role's
first block was skipped on through, the second block's `when:` already made it
skip too, and the run ended on the engine limit (exit 4) instead of failing.

## Fix

Unported `openstack.cloud` tasks now run the same synthesized import gate the
k8s and libvirt families use (`PythonModuleRunner.import_gate_for`, gate source
`openstack_cloud_import_gate_source`): on the target, `import openstack` and
either fail the task with the collection's own message or report the sentinel
that falls back to the designed unavailable-module skip.

The check half of the round diverged the same way (`ansible=0 krikri=4`, plus
the same extra report line): `keypair` declares no check-mode support, so real
answers `--check` with a plain skip and the task never reaches the import.
That is now stated once, in `OPENSTACK_CLOUD_WITHOUT_CHECK_MODE`, which both
the gate decision and the exit-4 accounting consult.

## Case

`playbook.yml` runs the role verbatim from `roles/`, so real's `Origin` block
is the role's own `tasks/main.yml` as in the round; the role's `tests/` tree
(the Galaxy install's self-referential `tests/roles/otc_keypair` symlink) is
not part of the failure path and is dropped. `expected.out` was captured from
real ansible-core 2.21.6 with `bin/krikri-capture-case` (exit 2), and
`inventory.ini` pins the interpreter on the `[local]` host, which silences the
discovery warning in both engines. The `--check` half cannot be replayed by
this case (a case has one flags.txt); it is pinned by
`test/integration/openstack_cloud_unavailable_module_import_gate_test.cr`,
along with the FQCN spelling, a check-mode-aware module and the
sdk-importable fallback.
