# 3635 - elements=dict list param given '' wraps the element failure as an outer list error

- Issue: https://github.com/weirdbricks/krikri/issues/3635
- Class: python module shim argument-spec wording

## What diverged

A playbook-local `library/` Python module validates through krikri's bundled
`ansible.module_utils.basic` shim. Its `_apply_argument_spec` ran the
`type: list, elements: ...` element loop inside the outer conversion `try`, so
an element failure (`check_type_dict('')` here) was reported as
`argument 'x' is of type str and we were unable to convert to list: ...`.

Real ansible-core 2.21.6's `_validate_elements` wraps per-element failures
separately as
`Elements value for option 'x' is of type str and we were unable to convert to dict: dictionary requested, could not parse JSON or key=value`.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
