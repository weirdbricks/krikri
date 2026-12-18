# 3038 - luisarizmendi.ocp_prereq_role

Issue: https://github.com/weirdbricks/krikri/issues/3038
Role: `luisarizmendi.ocp_prereq_role` (rocky, round `logs___1797611917`)

## What diverged

`tasks/ocp-dns.yml`'s `Write out named file` task renders
`templates/named.conf.j2`, whose reverse-zone line reads
`{{ dnsipaddr.split('.')[2] }}` (and `[1]`, `[0]`). With `dnsipaddr` empty,
real ansible fails task-arg finalization with
`object of type 'list' has no attribute 2`; krikri rendered the template and
continued with extra tasks.

## Cause

`TemplateActionPlugin`'s text-level `.split(...)` rewrite mapped a trailing
`[N]` to the split filter's second argument,
`(VAR | split(sep, N))`, treating the index as Python's `maxsplit` instead of
indexing the result. `split('.', 2)` on the empty string succeeds, so the
out-of-range subscript was never evaluated.

The rewrite now emits `(VAR | split(sep))[N]` (and keeps `split()` no-arg when
no separator is given). The engine's out-of-range list/tuple wording
("list object has no element 2") is also mapped through the shared
`Krikri.jinja_attribute_miss_wording` to ansible-core's
"object of type 'list' has no attribute 2" (live-verified vs 2.21.6).

## Fixture

The role's `templates/named.conf.j2` is copied verbatim; `tasks/main.yml`
keeps only the failing task with its `dest` adapted to the scratch tree.
