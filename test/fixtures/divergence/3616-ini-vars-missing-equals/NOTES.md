# #3616 - INI `[group:vars]` line without `=` silently ignored

- Issue: https://github.com/weirdbricks/krikri/issues/3616
- Area: INI inventory parser

**What diverged.** `parse_var_line` returned early for a line with no `=`,
so `justaword` was silently dropped and `x=1` still applied. Real's ini
plugin raises `Expected key=value, got: <line>`, reports the plugin failure
block, keeps the partially parsed host `w1` for named patterns, and stops
applying later `[web:vars]` lines. That error now flows through the existing
`IniInventoryError` path.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
