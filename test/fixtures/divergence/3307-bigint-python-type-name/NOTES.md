# #3307 - Python type name of a marked bigint on a scalar attribute miss

- Issue: https://github.com/weirdbricks/krikri/issues/3307
- Class: output gap (wrong type name in strict undefined wording)

## What diverged

`Krikri.python_type_name` named every JSON string `str`, including the
`BIGINT_SENTINEL_PREFIX`-marked strings that carry YAML integers wider than
Int64. Real ansible parses `999999999999999999999999` as a Python `int`, so
`{{ big.nope }}` fails with

    object of type 'int' has no attribute 'nope'

while krikri reported the same miss against `'str'`. `VarSubstitutor`'s
separate copy already checked `Krikri.bigint_digits`; the two helpers are now
one `Krikri.python_type_name` shared by both callers (`#3307`).

## Case

`playbook.yml` defines a wide integer and takes an attribute miss on it.
`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
