# #3054 - raw over ssh must let the remote login shell run the command

- Issue: https://github.com/weirdbricks/krikri/issues/3054
- Role: `AdnanHodzic.python-ubuntu-bootstrap` (rocky), round `round29960616`
- Class: output gap - raw failure wording

**What diverged.** For `raw:` without `executable:`, ansible's raw action
passes `executable=False` to `_low_level_execute_command`, which therefore
skips the `<shell> -c <quoted command>` wrap and hands the command straight
to the connection. Over ssh the remote login shell (bash on Rocky) runs it,
so a missing binary reports `bash: line 1: apt: command not found`. krikri
still wrapped raw's command in `/bin/sh -c` inside `SSHManager.exec`, so the
same task reported `/bin/sh: line 1: apt: command not found` (pre-fix) and an
explicit `executable:` was double-wrapped.

**Fix.** `SSHManager.exec` takes `wrap_command: false`, which
`execute_raw_direct` uses for remote raw tasks; the explicit `executable:`
wrap is already built by `execute_raw_direct` and is no longer wrapped again.

**Why the stub.** The difference only appears on a remote connection (the
local connection always runs the command through `/bin/sh -c`); `fake-ssh`
models sshd's login shell by executing the remote command string under bash
with `apt` absent from PATH, so the role task fails identically to the
issue's app-managed host without mutating the test machine.
