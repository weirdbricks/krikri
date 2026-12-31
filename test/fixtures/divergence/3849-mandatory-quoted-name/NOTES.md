# 3849 - mandatory quotes the undefined name without Python's repr

- Issue: https://github.com/weirdbricks/krikri/issues/3849
- Class: error-text quoting (split from the #3641 audit sweep, no role)

## What diverged

ansible-core's `mandatory` filter spells the undefined variable's name with
Python's `!r` (`plugins/filter/core.py`:
`name = f'{to_text(a._undefined_name)!r} '`), so a name holding a single
quote gets DOUBLE quotes:

- real 2.21.6: `Mandatory variable "it's" not defined.`
- krikri:      `Mandatory variable 'it's' not defined.`

krikri wrapped the extracted name in literal `'...'` at both message sites
(the engine's native filter registration and `VariableSubstitutor`'s
chain-based `mandatory_filter_error`), which is indistinguishable from
Python's repr only while the name holds no quote.

## Fixture

The issue's minimal playbook verbatim: `d` is defined, the subscript key
`it's` is not, and `d["it's"] | mandatory` fails the task. The `debug`
task-arg path and the `when:` path both run the fixed wording; the `.j2`
template path goes through the engine registration the unit test covers.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 (env.txt drops this box's CryptographyDeprecationWarning
capture noise); the tool's `exit_code.txt` pins real's rc=2 for the failed
task, which the replay asserts alongside the transcript.