# #2859 - template lookup returns rendered text instead of the value's native type

- Issue: https://github.com/weirdbricks/krikri/issues/2859
- Class: wrong result type from a lookup.

## What diverged

Real's `template` lookup templates through the engine's internal API
(`_engine.template`), which returns the render's NATIVE value when the whole
template is a single Jinja expression: `{{ 1 + 1 }}` is the int 2,
`{{ [1,2] }}` a list, `{{ true }}` a bool, `{{ none }}` None. Only a string
result keeps the source's trailing newline (Jinja's lexer chomps it, ansible
restores it for a str result).

krikri returned the rendered TEXT: `"2\n"` for `{{ 1 + 1 }}`, `""` for
`{{ none }}`, so `lookup('template', ...) + 1` failed with "unsupported
operand type(s) for +: 'NoneType' and 'int'" where real answered 3.

## What this fix reproduces

Both lookup arms hand back the native value for a whole-source `{{ expr }}`
template (the same single-expression native-value path `set_fact:` values
take): int/list/bool/None come back typed, and a string result still gets the
trailing-newline restoration. `type_debug` pins the Python type in the
transcript.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 (`ANSIBLE_PLAYBOOK_BIN=/usr/local/bin/ansible-playbook`).
