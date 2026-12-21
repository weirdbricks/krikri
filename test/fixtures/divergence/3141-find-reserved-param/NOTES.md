# 3141 - reserved `_ansible_` task parameter refusal

- Issue: https://github.com/weirdbricks/krikri/issues/3141
- Class: parser argument validation

Real ansible-core 2.21.6 refuses a user task parameter whose name starts
with `_ansible_` at playbook load (`[ERROR]: Invalid parameter specified
beginning with keyword '_ansible_' for action 'ansible.builtin.find':
'_ansible_foo'. The prefix '_ansible_' is reserved for internal use
only.`) with rc=1 before any play banner. krikri accepted it as an internal
key and ran the task. `expected.out` and `exit_code.txt` are from
`bin/krikri-capture-case` on ansible-core 2.21.6.
