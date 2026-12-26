# #3579 - include_vars as a handler crashes the whole run

- Issue: https://github.com/weirdbricks/krikri/issues/3579
- Task: a handler running `include_vars`
- Class: tier 1 behaviour (unhandled exception, "Plugin binary not found")

**What diverged.** The handler path is separate from the task path and knew
only `meta`, `include_tasks` and `reboot` among the controller-side actions.
`include_vars`, `validate_argument_spec` and `group_by` went to a plugin binary
that does not exist, and `set_stats` skipped its controller-side step. A task's
`include_vars` that reported a change also never notified.
