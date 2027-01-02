# 3953 - template_directives: hex int header value misreported as malformed

- Issue: https://github.com/weirdbricks/krikri/issues/3953
- Module: `ansible.builtin.template`

## What diverged

A `#jinja2:` header value written as a Python non-decimal integer literal
(`0x1`) is folded by `ast.literal_eval` into a Python `int`, so
TemplateOverrides' bool check reports `<class 'int'>`. krikri's
`python_literal_kind` only recognized decimal digits and reported
`ast.literal_eval`'s malformed-node failure instead.

## Fixture

The issue's template with a `trim_blocks: 0x1` header, run against localhost.
`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
