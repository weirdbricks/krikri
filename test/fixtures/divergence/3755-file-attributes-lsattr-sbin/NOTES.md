# 3755 - current_attr_flags runs bare lsattr instead of get_bin_path

Issue: https://github.com/weirdbricks/krikri/issues/3755

Ansible's `get_file_attributes` resolves `lsattr` through
`get_bin_path('lsattr', False)` - the task's PATH plus the sbin dirs, with
falsy PATH entries skipped. krikri ran a bare `lsattr` through the shell,
which searches a trailing empty PATH entry as the current directory. This
case makes that lookup divergence observable without mutating the host: the
task's PATH is `{{ playbook_dir }}/emptybin:` (chattr stubbed there), and a
stub `lsattr` in the case root is found only by the shell's cwd lookup. Real
ansible skips the empty entry, finds no lsattr, and records the missing
`attr_flags` as null; krikri read the stub's `e`.
