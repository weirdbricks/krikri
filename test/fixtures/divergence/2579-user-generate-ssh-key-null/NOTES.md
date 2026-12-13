# #2579 - ansible.builtin.user: explicit null for a default-less bool

- Issue: https://github.com/weirdbricks/krikri/issues/2579

**What diverged.** `generate_ssh_key` and `local` are declared without a
default in user.py's argument_spec, so `parameters.py` skips type
validation for an explicit null (same rule krikri already applied to
`hidden`/`password_lock`). krikri failed `argument 'generate_ssh_key' is
of type NoneType ...` where real ran the task.

`--check` plus a missing account keeps the case free of any account
mutation; real exits with the bare `{changed}` check-mode result.
