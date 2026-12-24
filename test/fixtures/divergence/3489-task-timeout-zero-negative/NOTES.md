# #3489 - task `timeout: 0`/negative handling unified across dispatch paths

- Issue: https://github.com/weirdbricks/krikri/issues/3489
- Real ansible-core 2.21.6, `ansible/_internal/_errors/_alarm_timeout.py`:
  `alarm_timeout(None)` and `alarm_timeout(0)` both yield with no alarm
  (0 disables the timeout); a negative (or >100000000) raises ValueError
  "Timeout N is invalid, it must be between 0 and 100000000." before any
  dispatch. A positive budget that expires fails the task with
  "Timed out after N second(s)." and a `timedout` result key.

Before the fix, krikri's local paths already treated 0/negative as no
deadline, but the ssh daemon gate used `task_timeout.nil?` and
`remaining_exec_timeout`/`task_timeout_kill?` used truthiness, so a raw
0/negative reaching PluginManager (bypassing the executor's validation)
bypassed the daemon on ssh while capping the one-shot exec at 1s. The
fix normalises once at every PluginManager entry and asks one predicate
(`task_timeout_applies?`: positive only) on every path, so daemon,
one-shot local, su, and ssh exec agree with real ansible.

`expected.out` is `bin/krikri-capture-case`'s capture from real
ansible-core 2.21.6 (`PYTHONWARNINGS=ignore`), never hand-edited. The
case is local-connection only: the ssh-path agreement is pinned by
`test/unit/plugin_manager_timeout_budget_test.cr` (raw 0/negative keep
the transport default), since no loopback ssh login was available while
authoring (sshd listens on :22 but this user has no authorized key for
it, and ssh is blocked in this environment).
