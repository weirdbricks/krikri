# #2983 - raw over ssh must give ssh a local pty on stdin

- Issue: https://github.com/weirdbricks/krikri/issues/2983
- Class: structured result payload / tty termios

**What diverged.** For a remote `raw:` task, ansible's ssh connection plugin
spawns ssh with a local pty on stdin (`pty.openpty()`, `stdin=slave`) whenever
it is not pipelining data, and adds `-tt`. OpenSSH therefore sends that local
pty's termios (OPOST/ONLCR, ECHO, ICANON, ISIG, 38400 baud) in the remote pty
request, and sshd installs those modes on the remote pty. krikri spawned ssh
with no pty on stdin, so ssh saw `isatty(0) == false`, sent an empty mode list,
and sshd cleared the remote pty's modes: every newline arrived bare `\n`
instead of `\r\n`, and the remote pty reported speed 0 with OPOST/ONLCR/ECHO/
ICANON/ISIG off - visible in the dustinrue.mysql round as apt output lines
without CRLF.

**Fix.** `SSHManager.exec` now opens a local pty and passes its slave as ssh's
stdin (falling back to the old pipe when no pty can be allocated), matching
ansible's non-pipelined spawn; `exec_script` keeps its script-bearing stdin
pipe.

**This case.** The issue's raw task is run against a fake ssh executable that
reports whether it received a cooked local pty on stdin and shapes its output
like the remote pty (CRLF and all flags on vs bare LF and cleared). The fake
allows the local termios difference to be observed and replayed without a live
sshd. `expected.out` was captured from real ansible-playbook 2.21.6 via
`bin/krikri-capture-case`.
