# #2984 - raw opens a second ssh master and leaks the known_hosts warning

- Issue: https://github.com/weirdbricks/krikri/issues/2984
- Role: `dustinrue.mysql` (ubuntu host, round `logs___1797463734`), krikri 0.9.3921.
- Class: tier 2 structured output - extra ssh warning line in raw's `stderr`/`stderr_lines`.

## What diverged

On a fresh host with `StrictHostKeyChecking=no UserKnownHostsFile=/dev/null`,
`gather_facts` opens the ssh ControlMaster and its first-contact known_hosts
warning is discarded by that successful task. A following `raw:` reuses the
same master under real ansible, so its result's `stderr` is only ssh's close
notice. Under krikri, raw passed `-tt` inside `extra_args` to `SSHManager.exec`,
whose `connection_sig` hashed all of `extra_args` into the ControlPath socket
name; raw therefore computed a different socket and started a second master,
and that fresh master's first-contact warning landed in raw's result.

Ansible's ssh connection plugin builds the control path from host, port and
user (`_create_control_path`) and appends per-exec `-tt` only as `other_args`
when building the command, so `-tt` never splits the master.

## Why the stub transport

The corpus harness runs locally; the control-master split needs an ssh
connection. `flags.txt` forces `-c ssh` and `inventory.ini` points
`ansible_ssh_executable` at `fake-ssh`, which executes the remote command
locally and prints the known_hosts warning the first time each ControlPath is
dialed (not on later dials riding the same master). `gather_facts: true` warms
the master exactly as in the issue, and the failing task is `raw: exit 7`.

## Fix

`SSHManager.connection_sig` ignores per-session `-t`/`-tt` flags when
fingerprinting the connection, while still passing them to ssh, so raw rides
the master gather_facts opened.
