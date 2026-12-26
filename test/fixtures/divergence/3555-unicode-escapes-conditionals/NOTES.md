# 3555 - decode octal, named, and long unicode escapes in conditionals

- Issue: https://github.com/weirdbricks/krikri/issues/3555
- Class: tier 1 behaviour (a `when:`/`assert:` string literal evaluated
  the wrong value, so a task skipped or an assertion failed)

## What diverged

Conditional-expression string literals go through the evaluator's
`decode_jinja_escapes`, which only handled `\n \t \r \a \b \f \v \\ \' \"
\x## \u####`. Real Jinja2 3.1.6 lexes expression literals with Python's
`unicode-escape` codec, so it also decodes octal escapes (`\1`, `\101`,
`\377`), `\N{NAME}`, and `\U########`. The evaluator now mirrors that
codec, including its syntax error on truncated/malformed hex escapes.

## Case

The issue's failing task (`'\1' == ctrl1`) plus the assert form and the
named/long escape matrix, all in `when:`/`assert:` clauses. `ctrl1` uses
the YAML-equivalent `"\x01"` escape (the issue's `"\^A"` is not valid
YAML double-quoted syntax). `expected.out` was captured from real
ansible-core 2.21.6 with `bin/krikri-capture-case`.
