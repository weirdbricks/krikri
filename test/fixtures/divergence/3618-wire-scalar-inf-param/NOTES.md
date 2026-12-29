# 3618 - non-finite scalar params on file modules

- Issue: https://github.com/weirdbricks/krikri/issues/3618
- Class: task-param wire / non-finite scalars

## What diverged

`stat: path: .inf`, `stat: path: .nan` and `copy: content: .inf` crashed the
param serializer (`Infinity not allowed in JSON`) and skipped the tasks. Real
coerces the native floats through Python str() (`inf`/`nan`) and runs them;
krikri now sends the sentinel-encoded native value and demotes it to Python
str() text.
