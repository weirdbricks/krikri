# #3905 - array_slicer slice bounds/step parsed as base-10 Int32 text

- Issue: https://github.com/weirdbricks/krikri/issues/3905

**What diverged.** The engine-fallback slice path parsed bounds and steps
with Crystal `String#to_i?` (base-10 Int32, no prefixes, underscores, variable
or arithmetic expressions, and overflow past Int32). Real Python evaluates
`0x1`, `1_0`, `10000000000000` (clamped) and `n` as slice indices, so a
templated operand that bottoms out at an undefined name fails with that name
rather than with Python's slice-bound TypeError.

`expected.out` is real ansible-core 2.21.6.
