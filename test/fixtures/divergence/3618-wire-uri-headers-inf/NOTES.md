# 3618 - non-finite value inside a mapping parameter

- Issue: https://github.com/weirdbricks/krikri/issues/3618
- Class: task-param wire / container with non-finite leaf

## What diverged

`uri: headers: {a: .inf}` raised `Infinity not allowed in JSON` while
serializing the mapping param, skipping the task. Real accepts the mapping and
fails later on the invalid URL (`unknown url type: 'not-a-url'`). krikri now
encodes nested non-finite floats safely in container params.
