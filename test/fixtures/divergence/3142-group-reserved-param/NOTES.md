# 3142 - reserved `_ansible_` task parameter refusal

- Issue: https://github.com/weirdbricks/krikri/issues/3142
- Class: parser argument validation

Real ansible-core 2.21.6 refuses `_ansible_check_mode` as a user task arg
at load time with rc=1 and the bare `[ERROR]` line. `expected.out` and
`exit_code.txt` are from `bin/krikri-capture-case` on ansible-core 2.21.6.
