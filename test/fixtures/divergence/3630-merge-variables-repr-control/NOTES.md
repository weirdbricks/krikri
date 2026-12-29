# #3630 - merge_variables repro escaped control characters

- Issue: https://github.com/weirdbricks/krikri/issues/3630
- Class: tier 1 behaviour (wrong error text)

**What diverged.** `merge_variables`' Python repr for nested strings in its
option errors did not escape control characters as `\xNN` the way
CPython repr() does; real emitted `['a\tb\x01']`, krikri emitted a raw
0x01 byte (turning into `\u0001` only in the JSON fatal dump).

**Repro origin.** merge_variables option-error repro.

`expected.out` was captured with `bin/krikri-capture-case` from real ansible-core 2.21.6.
