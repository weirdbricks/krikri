# #2927 - skipped children of a when:-false block omit the task path line at -vv

- Issue: https://github.com/weirdbricks/krikri/issues/2927
- Class: tier 2 structured output (the `task path:` provenance line at -vv
  and above).

**What diverged.** A task skipped because its enclosing block's `when:` is
false got its TASK banner and `skipping:` line but no `task path: <file>:<line>`
line. Real's default callback prints the path under every TASK banner whenever
verbosity >= 2, including the banner of a child skipped by the block's false
inherited condition.

**Fix.** `print_skipped_tasks` now calls `print_task_path` right after printing
each skipped child's banner, matching the other banner sites.

**Fixture.** The issue's repro playbook and inventory, with `-vv` in
`flags.txt`. `expected.out` was captured with `bin/krikri-capture-case` from
real ansible-core 2.21.6.
