# 3628 - native non-string values for str/path args at action pre-checks

- Issue: https://github.com/weirdbricks/krikri/issues/3628
- Class: executor param finalization / action-plugin pre-argspec type checks

## What diverged

`copy:` and its action siblings inspect raw `dest`/`src` arguments before the
module argspec's `check_type_str` runs. A native datetime or list reaching
that pre-check crashes real ansible with `_AnsibleTaggedDateTime` /
`_AnsibleTaggedList` / `_AnsibleTaggedDict` having no attribute `endswith`,
while krikri pre-rendered the native value as Python repr text and created a
file named after that text.

**Verified against real ansible-playbook 2.21.6** (`bin/krikri-capture-case`):
a whole-span templated `to_datetime` or tuple in `copy: dest:` fails the task
with the tagged-type AttributeError and writes no file.
