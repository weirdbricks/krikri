# 3955 - template #jinja2: header bytes literal misreported as malformed

- Issue: https://github.com/weirdbricks/krikri/issues/3955
- Class: python_literal_kind did not recognize Python bytes literals

## What diverged

Ansible evaluates each `#jinja2:` header value with `ast.literal_eval`, so
`b"A"` becomes a `bytes` value and TemplateOverrides' dataclass validator
reports `TemplateOverrides.variable_start_string must be <class 'str'> instead
of <class 'bytes'>`. krikri did not recognize the `b` prefix as a literal and
reported the malformed-node wording instead.
