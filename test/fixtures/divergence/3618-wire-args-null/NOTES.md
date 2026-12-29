# 3618 - empty task `args` keyword deprecation

- Issue: https://github.com/weirdbricks/krikri/issues/3618
- Class: parser / ModuleArgsParser deprecation

## What diverged

A null `args:` value is ignored by real with a deprecation warning
"Ignoring empty task `args` keyword. This feature will be removed from
ansible-core version 2.23.", the task mapping's Origin and the mapping/template
help text, then the task runs normally. krikri silently ignored the key with no
warning. Both the shared include-family and ordinary task paths now emit the
deprecation.
