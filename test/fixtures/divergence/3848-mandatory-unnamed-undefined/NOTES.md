# 3848 - mandatory invents 'value' for an unnamed undefined

- Issue: https://github.com/weirdbricks/krikri/issues/3848
- Class: filter behavior (split from the #3641 audit sweep, no role)

## What diverged

ansible-core's `mandatory` filter spells the undefined variable's name with
Python's `!r`, but ONLY when `_undefined_name` is set
(`plugins/filter/core.py`:
`if a._undefined_name is not None: name = f'{to_text(a._undefined_name)!r} '`
`else: name = ''`). The `undef()` Jinja global returns an `UndefinedMarker`
whose `_undefined_name` is `None` - it carries only a hint, never a name -
so core takes the `name = ''` branch and emits the nameless wording:

- real 2.21.6: `The filter plugin 'ansible.builtin.mandatory' failed: Mandatory variable not defined.`
- krikri:      `The filter plugin 'ansible.builtin.mandatory' failed: Mandatory variable 'value' not defined.`

krikri's engine-side message builder fell back to inventing the name
`'value'` whenever an undefined reached `| mandatory` without carrying one,
where core's `name = ''` branch leaves the name out entirely.

## Fixture

The issue's minimal playbook verbatim: `undef()` produces the nameless
strict undefined and `| mandatory` must fail with core's nameless wording.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 (env.txt drops this box's CryptographyDeprecationWarning
capture noise); the tool's `exit_code.txt` pins real's rc=2 for the failed
task, which the replay asserts alongside the transcript.