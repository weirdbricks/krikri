# #3506 - conditional groups and group names checked differently from re

- Issue: https://github.com/weirdbricks/krikri/issues/3506
- Module: `ansible.builtin.replace`
- Class: output gap (a raw PCRE2 wording where re names the error) and
  behaviour (a non-identifier group name accepted)

## What diverged

The `(?(` branch of the scan checked only the look-behind floor. A
conditional on a group the pattern never defines reached PCRE2, which
answered with its own wording (`reference to non-existent subpattern at
2`). A group name was accepted when it held any non-ASCII character, so
`(?P<€>x)` compiled where re rejects it.

Two claims in the issue were checked against real 2.21.6 and do not hold:
a conditional on a group that is still open is valid outside a
look-behind (`(a(?(1)x|y))` is accepted), so only a look-behind reference
to an open group is an error. A group defined after its conditional is
also valid (`(?(2)a|b)(x)(y)`).

```
 real 2.21.6 (and krikri after the fix):
 (?(1)a|b)          -> invalid group reference 1 at position 3
 (?<=(?(1)a|b))(x)  -> cannot refer to an open group at position 9
 (?P<€>x)           -> bad character in group name '€' at position 4
 krikri before:
 (?(1)a|b)          -> reference to non-existent subpattern at 2
 (?P<€>x)           -> subpattern name expected at 4
```

## Fixture

A conditional on a later group and one on an open group (both valid), the
three rejected shapes, and `(?P<é>x)`, the Unicode name that must still
compile. `expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
