# 3627 - single non-string param keys on controller-validated actions

- Issue: https://github.com/weirdbricks/krikri/issues/3627
- Class: module-arg parsing edge (non-string YAML keys)

## What diverged

Real ansible keeps YAML keys' native tagged types; a single non-string key
reaching a controller-validated action's argument-spec fails in Python's
unsupported-parameters join (`sequence item 0: expected str instance, <type>
found`). krikri stringified the key and reported Unsupported parameters
instead.
