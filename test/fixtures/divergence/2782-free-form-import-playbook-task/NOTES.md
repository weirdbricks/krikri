# #2782 - free-form import_playbook in tasks is a raw-params refusal

- Issue: https://github.com/weirdbricks/krikri/issues/2782

**What diverged.** ansible-core 2.21's `Task._post_validate_args` refuses a
free-form STRING argument for an action that does not take raw params,
before any action plugin runs: `import_playbook: child.yml` inside `tasks:`
fails with `Action 'ansible.builtin.import_playbook' does not support raw
params.`, the two-segment [ERROR] chain (task Origin, then a caused-by Origin
on the module KEY), the fatal dump, and rc=2. krikri ran the doc-only stub
module and failed with `module (import_playbook) is missing interpreter
line`, the 2.19-era behaviour. The mapping form
(`import_playbook: {file: child.yml}`) takes the stub-module path in both
engines and is not part of this case.

**Fixture.** The issue's repro play verbatim plus the `child.yml` it names
(never opened, since the task is refused first). `inventory.ini` pins the
interpreter on the `[local]` host so neither engine prints the discovery
warning. `expected.out` and `exit_code.txt` (rc=2) are real ansible-core
2.21.6.
