# #2976 - remote library module rejects __krikri_remote_tty as a parameter

- Issue: https://github.com/weirdbricks/krikri/issues/2976
- Class: a role-local/playbook-local Python module task failed on krikri where
  real ansible ran it

**What diverged.** Over a non-local connection, `probe` (a playbook-local
`library/probe.py` using `AnsibleModule(argument_spec=dict(text=...))`)
failed under krikri with:

```
Unsupported parameters for (probe) module: __krikri_remote_tty.
Supported parameters include: text.
```

while real ansible returned `ok` with `text: hi`.

**Root cause.** The executor marks every remote dispatch by adding
`__krikri_remote_tty` to the task's substituted params (it is what makes
the spawn plugins manufacture ssh's controlling terminal, issue #1728).
`PythonModuleRunner.build_module_args` forwarded every param except a small
denylist into the target-side module args, and the `BASIC_PY_SHIM`'s
`_apply_argument_spec` exempted only `_ansible_*` keys from the
unsupported-parameter check - so krikri's own bookkeeping key was reported
as a user typo. Real ansible never sends such a key to a module.

**Why the stub transport.** The marker is injected only on a NON-local
connection, and the corpus harness runs every case with `-c local`.
`flags.txt` overrides that with `-c ssh`, and `inventory.ini` points
`ansible_ssh_executable` at `fake-ssh`, which runs the "remote" command on
this same machine (the same shape as issue #1771's case).

**Fix.** `PythonModuleRunner` now filters its engine-internal marker keys
from both the new-style module args and the old-style key=value argv, and
the shim ignores krikri-internal marker keys in its unsupported-parameter
check. `test/unit/python_module_runner_test.cr` pins both sides.
