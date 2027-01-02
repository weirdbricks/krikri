# #3719 - dynamic hostvars key's evaluator errors must fail the task

- Issue: https://github.com/weirdbricks/krikri/issues/3719
- Task: a dynamic `hostvars[...]` key expression that raises while it is
  evaluated (here a test plugin error: `is search('[')`) fails the task like
  real ansible; it must not be swallowed into a nil fallback that renders
  "undefined".
- Class: tier 1 behaviour (task result: ok+undefined instead of failed)

Real ansible-core 2.21.6 fails finalization of the debug task with "The test
plugin 'ansible.builtin.search' failed: unterminated character set at
position 0". HostvarsContext.resolve_key_expr used to rescue every
evaluator error and fall back, so krikri rendered "val=undefined" and
reported ok=1.
