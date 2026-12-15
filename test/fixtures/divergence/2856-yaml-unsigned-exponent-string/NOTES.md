# #2856 - YAML scalars with an unsigned exponent are strings in real

- Issue: https://github.com/weirdbricks/krikri/issues/2856

**What diverged.** PyYAML 1.1's float resolver requires a dot in the mantissa
AND a signed exponent, so `1e15`, `1e-5` and `1.5e3` resolve to strings while
`1.5e+3` is a float. Crystal's YAML core schema accepts any exponent, so
krikri typed all four as floats. The case reports `is string`/`is float` and
the value for each, from a playbook `vars:` entry and from a YAML inventory,
so both loader surfaces are pinned.
