# #3376 - PythonPattern PCRE2 error-position mapping and syntax edge cases

- Issue: https://github.com/weirdbricks/krikri/issues/3376
- Module: `ansible.builtin.replace`
- Class: output gap (wrong error positions/wording) and behaviour (valid
  patterns rejected)

## What diverged

The rewrite table mapped only output length, not the source span length, so
every PCRE2 error offset after a length-changing rewrite landed at the wrong
source character (`[:x:])` reported 4 instead of 5, `\101)` 1 instead of 4,
`(?u:abc))` 7 instead of 8, `(?u)abc)` 3 instead of 7). In-class `[`
escaping, inline-flag drops and multiline `^` rewrites were not recorded at
all. A `(?#...)` comment also cleared the parser's at-start flag, rejecting
valid `(?#x)(?i)a`, an atomic group `(?>ab)` inside a look-behind had no
measurable width, and truncated `\N{`, `(?P<` and `(?P=` were worded as
unterminated names where re says `missing character name` / `missing group
name`.

## Fixture

Invalid patterns whose error positions pass through every length-changing
rewrite form, the two valid patterns that were rejected, and the three
truncated-syntax wordings. `expected.out` was captured from real
ansible-core 2.21.6 with `bin/krikri-capture-case`.
