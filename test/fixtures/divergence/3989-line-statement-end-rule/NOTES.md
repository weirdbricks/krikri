# 3989 - template_directives: line-statement end emulation truncates multi-line string literals and eats the next line's indentation

Issue: https://github.com/weirdbricks/krikri/issues/3989

Jinja's line-statement end rule is `\s*(\n|$)` at a token boundary, and the
body is tokenized with full tag rules (strings may span raw line breaks), so
the next line's leading whitespace stays data and a string literal can cross
a newline. `TemplateDirectives` had scanned to the first raw newline and then
consumed all following whitespace, dropping indentation and truncating the
body.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
