# #3956: strict-undefined probe re-runs role-local filter_plugins filters

Issue: https://github.com/weirdbricks/krikri/issues/3956

The strict-undefined probe re-renders a conditional expression before the
regular evaluation. Its `Krikri.probe_has_side_effecting_call?` guard did not
receive the variable scope, so a role-local `filter_plugins/*.py` filter
called from the condition (for example `('' | bump(count_dir))`) was not
recognized. The `only_read_lookups?` escape hatch also treated a condition
with no lookup at all as replayable, re-enabling the probe, and a numeric-str
filter result was re-evaluated structurally to recover its type. Together
these ran a role-local filter once per probe/evaluation instead of once.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`. The counter file must read `2` after the two
bumping conditions: one execution per condition, matching real ansible.
