# 3769 - pow/log name lazy containers instead of plain list/dict

- Issue: https://github.com/weirdbricks/krikri/issues/3769
- Class: filter TypeError wording (Python type name)

## What diverged

Ansible templates task arguments into `_AnsibleLazyTemplateList` /
`_AnsibleLazyTemplateDict`, and `real_number`'s TypeError for `pow`/`log` on a
container names that lazy class. krikri hardcoded the plain Python names
`list`/`dict`.
