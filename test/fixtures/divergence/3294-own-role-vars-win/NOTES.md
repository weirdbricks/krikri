# #3294 - a role's own vars outrank another role's exported vars

- Issue: https://github.com/weirdbricks/krikri/issues/3294
- Class: output gap (the [ERROR] chain innermost Origin / winning value)

Two roles define `shared_key` in their `vars/main.yml`, and the first role's
task reads it. Real ansible-core 2.21.6 merges every role's exported vars
first and the running role's own vars after them (`VariableManager.get_vars`),
so the first role's definition wins and the innermost Origin points at its
own vars file, although the second role is listed later.

The origin scans merged these two layers the other way round.
`expected.out` was captured from real ansible with `bin/krikri-capture-case`.
