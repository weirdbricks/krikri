# #3422 - debug var dict class name

- Issue: https://github.com/weirdbricks/krikri/issues/3422

`python_class_name` in `src/krikri/argspec_validator.cr` answered "str"
for a Hash, while `native_type_name` in ansible-core 2.21.6
(`ansible/module_utils/common/parameters.py`) answers "dict". The
`debug: var:` callable (`_check_type_str_no_conversion`) embeds that
name, so before the fix krikri reported `argument 'var' is of type str`
for `var: {a: 1}` where real ansible-playbook 2.21.6 reports
`argument 'var' is of type dict`. `expected.out` captured from real ansible-core
2.21.6 via `bin/krikri-capture-case`.
