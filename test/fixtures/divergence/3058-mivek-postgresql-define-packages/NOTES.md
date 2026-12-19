# 3058 - mivek.postgresql: `| list` over a deferred undefined member succeeds

- Issue: https://github.com/weirdbricks/krikri/issues/3058
- Role: `mivek.postgresql` (rocky), round round29960638
- Evidence: `logs___1797635712/mivek_postgresql/compare_cold.diff`
- Class: behavioural bug (a task failed on ansible, succeeded on krikri)

## What diverged

`Define postgresql_packages` renders
`{{ __postgresql_packages | list }}` while `postgresql_version` is undefined
inside each list item's own template. Real ansible finalizes every member of
the container the filter returns and fails the `set_fact` arg with
`'postgresql_version' is undefined`; krikri's filter-chain deferral left the
raw template member in the list and stored it as a fact, so the role ran on to
the next task instead.

## Why

`VarSubstitutor.deferred_leaf_leak` treated a quoted occurrence of a deferred
leaf as an untouched container member and skipped it. A task argument or fact
stores the whole container, so its serialized members are reads: only a leaf
the expression itself wrote as a quoted literal stays exempt.

## Fixture

`roles/mivek.postgresql/` carries the round's `tasks/variables.yml`,
`vars/main.yml` and the `import_tasks` entry from `tasks/main.yml`, so the
failing task and the Origin lines match the round. `expected.out` is
`bin/krikri-capture-case`'s capture from ansible-core 2.21.6.
