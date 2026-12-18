# Issue #2988 - jaredledvina.sensu_go_ansible: combine over role-default dict drops nested fact deprecation

- Issue: https://github.com/weirdbricks/krikri/issues/2988
- Role: `jaredledvina.sensu_go_ansible` (ubuntu), installed from galaxy at 3.0.0
- Class: output gap (missing INJECT_FACTS_AS_VARS block for a nested leaf of a combine operand)

## What diverged

The role's defaults hold repo dicts whose nested `apt.deb` leaves read
`ansible_distribution` and `ansible_distribution_release`, and
`tasks/repo/sensu_go/apt.yml`'s merge task does
`sensu_go_repos | combine(sensu_go_repos_overrides, recursive=True)`.
Real ansible finalizes the combine result's nested leaves and prints one
INJECT_FACTS_AS_VARS block at the first fact-naming leaf
(`defaults/main.yml:4:10`, and `:9:10` for the community repo merge). krikri's expression read-path walk treated a
filter operand's nested members as unreached unless the outer filter was
member-preserving, and `combine` was missing from that set, so the block was
suppressed.

## Case

The two repo-default dicts and the two combine merge tasks copied from the
role, trimmed to the failing set_fact operations. `expected.out` was captured
with `bin/krikri-capture-case` from ansible-core 2.21.6.
