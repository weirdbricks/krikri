# 3618-native-mode-lookup-sideeffect

- Issue: https://github.com/weirdbricks/krikri/issues/3618
- Class: mode octal rescue re-evaluation side effect

## What diverged

The mode octal rescue re-evaluated the whole-span expression after substitution, running a side-effecting lookup twice.

Real runs the lookup once (count=1); krikri ran it twice (count=2).
