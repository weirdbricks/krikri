# 3552 - pip empty executable: runs `freeze` instead of failing discovery

- Issue: https://github.com/weirdbricks/krikri/issues/3552
- Role: afonsog.k8s_base (ubuntu), round round29970669,
  `tasks/install-pip-modules.yml` -> `install-pip-module.yml`
  "install setuptools with pip"
- Evidence: `logs___1798239563/afonsog_k8s_base/compare_check.diff`

## What diverged

Under `--check` the role's `find pip binary` shell task is skipped, so the
included task's `executable: "{{ pip_binary_path }}"` renders empty.
Ansible's pip module passes that empty name to `get_bin_path`, which finds
nothing, and fails with `Unable to find any of  to use.  pip needs to be
installed.` (two spaces). krikri probed it with `sh -c 'command -v '`,
which exits 0 with no output, so discovery returned an empty pip path and
check mode then ran the bogus command `freeze`, failing with a local
exec ENOENT instead.

## Case

The role's failing task with its role vars inlined. `expected.out` is
`bin/krikri-capture-case`'s capture from ansible-core 2.21.6.
