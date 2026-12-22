# Issue #3183: Match ansible-core's ssh command-line options and order.
- Issue: https://github.com/weirdbricks/krikri/issues/3183
- Class: tier 2 structured output - the ssh argv passed to ssh / an
  ansible_ssh_executable wrapper differed from ansible-core's ssh
  connection plugin (default ssh_args, keepalive options, option spelling
  and order, ControlPath shape).
