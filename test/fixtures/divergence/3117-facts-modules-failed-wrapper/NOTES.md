# 3117 - the failed_modules wrapper over several fact modules

- Issue: https://github.com/weirdbricks/krikri/issues/3117
- Modules: `gather_facts` action + `package_facts` + `service_facts`
- Class: tier-1 behaviour (failure shape + structured output)

## What diverged

Two FACTS_MODULES entries that both fail make real report the gather_facts
action's failed_modules wrapper: `[ERROR]: Task failed: Action failed: The
following modules failed to execute: package_facts, service_facts.` with
ONE Sub-Event per failed module (1 of 2 / 2 of 2) and the fatal line
carrying `{"ansible_facts": {}, "changed": false, "failed_modules": {...},
"msg": ...}`. krikri always ran setup alone, reported ok, and never
produced the wrapper for the implicit gather at all.

## Why

Real's `run()` books every failed entry under `failed_modules[<entry as
written>]` and wraps them in `result_dict_from_captured_errors("The
following modules failed to execute: <names>.")`; the display hangs each
failed module's own message off that as a Sub-Event. `fact_path` is NOT
one of the setup-specific arguments `_get_module_args` pops, so it reaches
each non-setup entry's own argument spec and fails there - the two failures
this case pins.

The explicit `ansible_facts_parallel: false` keeps the SERIAL form: the
parallel path's failed payloads carry a random `ansible_job_id` (plus
`finished: true`), which no transcript can pin - that shape is asserted by
a regression test instead.

## Fixture

Minimal repro (implicit gather, two failing entries). `expected.out`
captured from real ansible-core 2.21.6 with `bin/krikri-capture-case`;
`exit_code.txt` records rc=2 (the failed task's exit).
