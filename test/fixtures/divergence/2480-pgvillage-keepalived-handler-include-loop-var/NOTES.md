# #2480 - a looped handler's include_tasks: must bind its loop item in the loaded file

- Issue: https://github.com/weirdbricks/krikri/issues/2480
- Role: `pgvillage.keepalived` (v0.3.5), rocky, cold phase, round
  `logs___1796813988`.
- Input: the role's `handlers/main.yml` verbatim, its
  `tasks/restart_host.yml` with the `ansible.builtin.systemd_service`
  calls replaced by `ansible.builtin.debug` (the divergence is the loop
  binding every task in that file names, not what the module does), and
  `keepalived_restart_delay: 0` so the settling pause skips instead of
  sleeping the role's default of 10 seconds. The `until:`/`retries:`
  service poll task is left out: a module that reports no `ActiveState`
  cannot reproduce it.

**What diverged.** The role restarts keepalived one host at a time: a
`run_once` handler does `include_tasks: restart_host.yml` over
`ansible_play_batch` with `loop_control.loop_var:
keepalived_restart_host`, and the included file names that variable in
its task names, its args and its `delegate_to:`. krikri loaded the file
without threading the include statement's loop binding into it, so the
first included task failed with

```
RUNNING HANDLER [pgvillage.keepalived : Restart keepalived on << error 1 - 'keepalived_restart_host' is undefined >>] ***
fatal: [testhost -> {{ keepalived_restart_host }}]: FAILED! => {"changed": false, "msg": "Task failed: 'keepalived_restart_host' is undefined"}
```

plus a spurious `[WARNING]: Encountered 1 template error.` block. Both
of the remaining `RUNNING HANDLER` banners were lost with it, and the run
recapped `ok=11 failed=1` where real ansible restarted keepalived on the
notified host and finished `ok=15 changed=6 failed=0`.

**Fix.** One shared binder,
`TaskExecutor#propagate_include_loop_binding`
(`src/krikri/task_executor/executor_blocks_includes.cr`), now threads the
include statement's `loop_control.loop_var` (or `item`) and `index_var`
into every task a run-time include loads. It replaces the two hand-rolled
copies on the regular `include_tasks:`/`include_role:` paths and adds the
handler path (`#load_handler_include_file`), which had no binding at all -
that is why only a handler's looped include diverged. Regular tasks were
unaffected, which the issue's own diff confirms: the same role's task-level
includes ran fine.
