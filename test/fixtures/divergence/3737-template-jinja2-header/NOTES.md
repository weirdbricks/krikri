# 3737 - template action's `#jinja2:` header parser ignores non-boolean overrides and skips validation

Issue: https://github.com/weirdbricks/krikri/issues/3737

The template action plugin's `#jinja2:` header parser only mapped
`trim_blocks`/`lstrip_blocks` and silently skipped unknown keys, missing
colons, empty pairs and a header with no trailing newline. Real
ansible-core 2.21.6 applies every TemplateOverrides field (here the
`variable_start_string`/`variable_end_string` delimiters) and raises
`Syntax error in template: Invalid '#jinja2:' override key 'bogus'.` for
an unknown key.
