# 3845 - mandatory treats a false msg as absent

- Issue: https://github.com/weirdbricks/krikri/issues/3845
- Class: filter behavior (split from the #3641 audit sweep, no role)

## What diverged

ansible-core's `mandatory` filter tests `msg is not None` and raises
`to_text(msg)` for ANY non-None msg (`plugins/filter/core.py`:
`if msg is not None: raise AnsibleFilterError(to_text(msg))`). krikri's
engine-side message builder treated falsy msgs - `false`, `''` - as ABSENT
and fell back to the default wording:

- real 2.21.6: `The filter plugin 'ansible.builtin.mandatory' failed: False`
- krikri:      `The filter plugin 'ansible.builtin.mandatory' failed: Mandatory variable 'value' not defined.`

## Fixture

The issue's minimal playbook verbatim: `undef()` produces the strict
undefined and `| mandatory(false)` must fail with `False` - Python's
`to_text(False)`.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 (env.txt drops this box's CryptographyDeprecationWarning
capture noise); the tool's `exit_code.txt` pins real's rc=2 for the failed
task, which the replay asserts alongside the transcript.