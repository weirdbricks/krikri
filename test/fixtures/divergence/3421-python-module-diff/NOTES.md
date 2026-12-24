# 3421 - a python module never saw the task's diff mode

- Issue: https://github.com/weirdbricks/krikri/issues/3421
- Module: a playbook-local `library/difftest.py` (new-style, AnsibleModule)
- Class: behaviour (module-visible `_diff` / result diff)

**What diverged.** `PythonModuleRunner.build_module_args` hardcoded
`_ansible_diff` to false, so a python module's `module._diff` was always
false: `--diff` and a task's `diff:` keyword never reached it, and a module
that builds its diff only under `_diff` returned no diff at all.

**What real does.** The action layer hands every module
`_ansible_diff = self._task.diff` (plugins/action/__init__.py
`_update_module_args`), and the task's `diff` is the keyword when set, the
--diff flag otherwise, so `diff: false` suppresses the diff under --diff and
`diff: true` produces it without the flag.

**Fixture.** `flags.txt` runs the case with `--diff`. The tasks cover the
flag alone, `diff: true` and `diff: false` overriding it, and `check_mode`
with and without the keyword. Each debug message records what the module saw
(`_diff` and check mode), and the diff body prints wherever real prints it.
`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
