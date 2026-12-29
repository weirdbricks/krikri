# 3622 - module results containing literal marker strings

- Issue: https://github.com/weirdbricks/krikri/issues/3622
- Class: result wire / module-returned literal U+E000 marker strings

## What diverged

A module (or command output) returning the literal string `\uE000bigint:123` or
`\uE000nonfinite:Infinity` was rewritten by krikri as a wide integer or
non-finite float. krikri now escapes raw result strings when parsing the plugin
wire and reserves separate plugin-internal markers for its own generated
bigint/nonfinite values.
