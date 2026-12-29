# 3618-native-custom-filter-side-effect

- Issue: https://github.com/weirdbricks/krikri/issues/3618
- Class: Custom filter double evaluation in strict-undefined probes

## What diverged

Strict-undefined probes re-evaluated spans containing custom filter_plugins calls, and the whole-span native wire re-evaluated numeric-looking results, so a side-effecting custom filter ran more than once per param.

Real runs the custom filter once per task param; krikri ran it twice (numeric/non-numeric) or more.
