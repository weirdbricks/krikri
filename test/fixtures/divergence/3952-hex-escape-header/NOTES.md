# 3952 - template_directives: header strings don't decode \xNN escapes

- Issue: https://github.com/weirdbricks/krikri/issues/3952
- Class: `#jinja2:` header string values only decoded `nrt\"'` escapes, not Python's full escape set

## What diverged

Ansible parses every `#jinja2:` header value with `ast.literal_eval`, so
`variable_start_string: "\x41"` becomes the single character `A`, which collides
with the template's literal `A 1+1 A` and fails with a template syntax error.
krikri left the escape as the four characters `\`, `x`, `4`, `1`, so Jinja never
saw the `A` delimiter and rendered a changed file.
