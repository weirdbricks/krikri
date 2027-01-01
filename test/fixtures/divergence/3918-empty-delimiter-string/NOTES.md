# 3918 - template_action_plugin treats an explicit empty delimiter string as unset

- Issue: https://github.com/weirdbricks/krikri/issues/3918
- Class: delimiter_param defaulted an explicit empty Jinja delimiter to the built-in delimiter

## What diverged

Ansible's template action plugin keeps the value `args.get('variable_start_string', '{{')`
returns, so an explicit `variable_start_string: ""` reaches Jinja's environment with an
empty opener. Real Jinja2 matches that empty opener at every position, so `{{ 'x' }}` is
lexed as an expression beginning with `{` and fails with `Syntax error in template:
expected token ':', got '}'`. krikri treated the empty string as absent, substituted the
`{{` default, and rendered `x`.
