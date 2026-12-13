# #2710 - a playbook/role `library/*.py` module ignores its own argument_spec

- Issue: https://github.com/weirdbricks/krikri/issues/2710
- Class: behaviour - unknown/invalid parameters accepted where real fails

## What diverged

For a python module shipped in a playbook's or role's `library/`, real
ansible runs the module's own `AnsibleModule(argument_spec=...)`, so an
unknown parameter, a missing required one, an out-of-choices value or an
unconvertible typed value FAILS the task with `Module failed: ...`. krikri
ran the module body and reported `ok`: the shim `AnsibleModule` this engine
writes on the target accepted every extra key into `params` and had no
choices/type-message validation.

## Root cause

`BASIC_PY_SHIM` in `src/krikri/python_module_runner.cr` is what runs on the
target in place of ansible-core's `module_utils/basic.py`. Its
`_apply_argument_spec` copied unknown keys straight into `self.params`
instead of reproducing `_get_unsupported_parameters`; it also skipped
`choices`, used its own shortened type-error wording, and did not coerce
spec defaults. Real's `AnsibleModule.__init__` fails on
`validation_result.errors[0]`, with the unsupported-parameter error appended
last, so required/type/choices errors win over an unknown key - the shim now
follows that order and real's exact message text.

## Fixture

`library/probelib.py` is the issue's own module (`text` str). The play pins,
in one transcript: the unknown-parameter repro (its first module contact, so
the failure carries the discovered-interpreter fact and warning), a known str
param given a list (real coerces, so `TEXT=ok [1]`), `required: true`
omitted, an invalid `choices` value, the `choices` default, an unconvertible
`int`, spec defaults coerced to their declared types, and a `no_log` param
beside the unknown one. The second play runs the same module through
`roles/proberole/library/`. `*-check/` replays the unknown parameter under
`--check`, which real still fails (validation precedes basic.py's
check-mode gate).

`expected.out` is real ansible-playbook 2.21.6's transcript, captured through
`bin/krikri-capture-case`, never krikri's output.
