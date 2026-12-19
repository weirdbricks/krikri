# 3062 - pip check-mode probe fails with `list --format=freeze` argv

- Issue: https://github.com/weirdbricks/krikri/issues/3062
- Role: laniakea.luks_encryption (ubuntu), round round29960621,
  `tasks/dependencies.yml` "Create venv and install pip"
- Evidence: `logs___1797635712/laniakea_luks_encryption/compare_check.diff`

## What diverged

In check mode `ansible.builtin.pip` calls `_get_packages`, which tries
`pip list --format=freeze` and falls back to `pip freeze`; when both fail
`_fail` reports the fallback command, `cmd: [<venv>/bin/pip3, "freeze"]`.
The role's `/opt/pyluks` venv pip could not import `pip._internal`, so the
probe died. krikri's check-mode failure path hardcoded the first probe's
argv instead, reporting `cmd: [<venv>/bin/pip3, "list", "--format=freeze"]`.

The task's real-run freeze snapshot already reported the fallback argv
(issue #2194); this pins the same for check mode.

## Case

The role's pip task with its defaults inlined. The round's broken venv
cannot be committed, so setup tasks under `check_mode: false` build one
under `{{ playbook_dir }}`: `bin/activate` (so neither engine tries to
create it) plus a `bin/pip3` failing with that pip's traceback. Both
engines reach the same real pip-module code paths under `--check`.

`expected.out` is `bin/krikri-capture-case`'s capture from ansible-core
2.21.6.
