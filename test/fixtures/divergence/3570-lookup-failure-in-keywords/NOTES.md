# #3570 - a lookup that raises inside a task keyword ended the whole run

- Issue: https://github.com/weirdbricks/krikri/issues/3570
- Task: lookup, filter and load failures in `failed_when:`, `changed_when:`,
  `until:`, `when:`, `assert:`, loop sources, `include_vars:`, `include_tasks:`,
  `delegate_to:`, `become:`, `async:`, `timeout:`, `no_log:`, `ignore_errors:`,
  `loop_control.label`, handlers and block rescue
- Class: tier 1 behaviour (unhandled exception instead of a failed task)

**What diverged.** Each keyword site rescued its own list of exception classes,
and most lists lacked the lookup errors, so the exception left the run. real
fails the one task for that host: `ignore_errors`, `rescue`, `always`, later
tasks and hosts, and the recap all behave as for any failure. `until:` does not
retry, `loop_control.label` only warns, and an unused `include_role` var stays
lazy.

**Fixture.** The two plugins sit next to the playbook; `--forks 1` keeps the
two-host play's order stable. `command` output is avoided except where the
task fails before the module runs, so no times are recorded.
