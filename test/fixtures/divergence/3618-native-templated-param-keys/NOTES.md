# 3618-native-templated-param-keys

- Issue: https://github.com/weirdbricks/krikri/issues/3618
- Class: Templated task-param keys

## What diverged

krikri rendered every task param key, while real ansible only templates arg keys inside the set_fact action plugin (and set_stats' data sub-keys); debug/command with a templated key must fail Unsupported parameters on the raw key, while set_fact and set_stats keys still render.

Real rejects templated task-param keys for debug/command with Unsupported parameters; krikri rendered them and ran the task. set_fact/set_stats keys are templated by their action plugins.
