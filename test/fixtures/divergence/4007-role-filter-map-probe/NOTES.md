# #4007: probe misses filter names passed as strings to map/select

Issue: https://github.com/weirdbricks/krikri/issues/4007

`Krikri.probe_has_plugin_filter_call?` only scanned filter names after `|`,
ignoring the quoted filter-name argument to `map`/`select`/`reject`/
`selectattr` (here `map('bump', count_dir)`). The probe and structured
re-evaluation therefore ran the role-local `bump` filter twice per condition
instead of once, leaving the counter at 4 rather than 2.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`. The counter file must read `2` after the two
bumping conditions: one execution per condition, matching real ansible.
