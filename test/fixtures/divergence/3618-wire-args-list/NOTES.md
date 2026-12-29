# 3618 - list-valued task `args` keyword

- Issue: https://github.com/weirdbricks/krikri/issues/3618
- Class: parser / ModuleArgsParser task args keyword validation

## What diverged

`args: [a, b]` was silently ignored instead of failing the playbook load with
real's parser error rc=4, Origin at the args value and the mapping/template
help text. krikri now validates every task's `args:` keyword.
