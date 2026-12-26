# #3580 - a failing lookup in retries, check_mode, args and other keywords is ignored

- Issue: https://github.com/weirdbricks/krikri/issues/3580
- Task: any task with a templated keyword that nothing happened to read
- Class: tier 1 behaviour (a failed task succeeded)

**What diverged.** ansible post-validates every keyword of a task that passed
its `when:`, at play, block and task level. krikri templated a keyword only where
its value was consumed, and those consumers fell back to a default when the
template raised (`args:` and a templated `include_vars: name:` were never
templated at all). `run_once:`/`any_errors_fatal:` are templated by the strategy,
so their failure ends the run.
