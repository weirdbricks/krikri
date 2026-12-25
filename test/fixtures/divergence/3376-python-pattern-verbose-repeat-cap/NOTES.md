# #3376 - PythonPattern verbose-mode scanning, class-range parse order and repeat caps

- Issue: https://github.com/weirdbricks/krikri/issues/3376
- Module: `ansible.builtin.replace`
- Class: output gap (wrong error wording/positions, valid patterns rejected)

## What diverged

`(?x)` verbose-mode whitespace and `#` comments were scanned as live
pattern text: a `(` or `[` inside a comment could open a group or class,
a range-looking comment was rejected, and a multiline pattern's errors
lacked CPython's `(line L, column C)` suffix. Class ranges were validated
in a post-scan pass, so a later unrelated parse error could be reported
before an earlier bad range (`[z-a]\N{`). PCRE2 caps a literal quantifier
at 65535 while Python's re accepts every bound below MAXREPEAT, so
`a{65536}` failed instead of matching nothing, and high bounds after an
unusable/quantified item were worded as the cap error rather than re's
parse-time `nothing to repeat` / `multiple repeat`; `{,}` was passed to
PCRE2 as literal text instead of Python's `{0,MAXREPEAT}`.

## Fixture

Verbose comments that contain class/group tokens, a comment inside a
look-behind, scoped `(?-x:...)`, whitespace inside a brace quantifier, a
verbose error position with the line/column suffix, class-range parse
order against a later invalid escape, the 65535 repeat cap cases, `{,}`,
and high-bound quantifier error precedence. `expected.out` was captured
from real ansible-core 2.21.6 with `bin/krikri-capture-case`.
