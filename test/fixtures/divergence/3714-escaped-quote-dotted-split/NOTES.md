# #3714 - variable_lookup: split_dotted_parts reimplements quote scanning without escapes or bracket depth

- Issue: https://github.com/weirdbricks/krikri/issues/3714
- Class: tier-1 resolution gap in an escaped-quote key in a dotted path

## What diverged (live-verified against ansible-core 2.21.6)

`VariableLookup#split_dotted_parts` used its own quote scanner that closed a
quoted literal at an escaped quote (`\"`), and tracked only parentheses, not
brackets. A dotted path such as `"A\".B".lower()` was split inside the literal
and resolved nil, so a `when:` is-string/sequence test answered false and the
task skipped; real ansible keeps the literal whole and runs the task.

Separately, inline `{{ d["a\"b"].c }}` failed while `d` held the key `a\"b`:
the strict-undefined probe reparsed the span with Jinja's decoding literal
mode instead of the inline verbatim one, unescaped `\"` to `"` and reported
`object of type 'dict' has no attribute 'a"b'`. Real ansible keeps the
backslash in inline `{{ }}` literals and resolves the `a\"b` key.

## Fix

`split_dotted_parts` routes through the shared `QuoteScanState` (escapes stay
inside the literal) and tracks `([{` / `)]}` nesting so dots inside a bracket
index expression are not path separators. The strict-undefined probe takes a
decode mode so inline task-param spans keep their backslashes while `when:`
expressions still decode escapes normally.

## Case

The issue's `d["a\"b"].c` task plus the escaped-quote literal method paths in
`when:` tests; `expected.out` is `bin/krikri-capture-case`'s capture from
ansible-core 2.21.6.
