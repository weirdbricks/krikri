# 3622 - user strings matching wire marker prefixes

- Issue: https://github.com/weirdbricks/krikri/issues/3622
- Class: parameter wire / user strings colliding with U+E000 marker prefixes

## What diverged

User-authored strings starting with one of krikri's U+E000 marker prefixes
(`native:`, `nonstring:`, `quoted:`, `list:`, `bigint:`, `nonfinite:`, ...) were
decoded as engine markers: literal `"\uE000nonstring:7"` became `"7"`, quoted
became `"abc"`, and variables holding such text collided when templated into
params or copy content. krikri now escapes marker-namespace characters on entry
and restores them at the plugin/display/file boundaries.
