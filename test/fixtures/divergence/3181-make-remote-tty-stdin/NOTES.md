# #3181 - tehtbl.dotfiles: make's children need real's ssh -tt tty stdin

- Issue: https://github.com/weirdbricks/krikri/issues/3181
- Role: `tehtbl.dotfiles` (ubuntu), round `logs___1797903518`
- Class: behavioural bug - exit code differs: ansible failed rc 2, krikri ok rc 0

**What diverged.** The role's `make install all dotfiles for users` task runs
`community.general.make` with target `all`. Its Makefile runs a post-actions
script whose `tmux new` validates `$TERM` against the target's terminfo only
when fd 0 is a tty. Real ansible's ssh connection adds `-tt` to every
non-pipelined module dispatch (`use_tty` default true), so the module process
and gmake's recipe shell inherit a pty on stdin; the controller's
`TERM=xterm-ghostty` has no terminfo entry on the Ubuntu target, so tmux
fails, the script exits 1 and gmake fails the task with rc 2. Krikri's
transport never requests a pty and `plugins/make.cr`'s `remote_exec` child
inherited the plugin's non-tty stdin pipe, so tmux skipped the terminfo check
and the task reported changed rc 0.

**Why the stub transport.** The divergence only exists on a non-local
connection: real's local connection gives the module process a pipe, not a
pty. The corpus harness normally runs `-c local`; `flags.txt` overrides it
with `-c ssh`, and `inventory.ini` points `ansible_ssh_executable` at
`fake-ssh`, which executes the remote command locally and gives it a pty on
stdin when ssh was passed `-tt` (real ansible) and a pipe when it was not
(krikri). The Makefile prints which path fd 0 took and fails on the tty
branch, standing in for tmux's terminfo check without depending on the host
having tmux or missing xterm-ghostty terminfo.

**Fix.** `BasePlugin#remote_child_stdin` is now the one place a remotely
dispatched module child gets real's pty stdin: `BasePlugin#remote_exec`
passes it through `LocalExecutor.exec`'s new `stdin:` parameter (covering
make, shell and every other plugin that shells out remotely), and
`plugins/command.cr` uses the same helper instead of its own copy of the
`__krikri_remote_tty`/`ControllingTty.slave_io` logic.

`expected.out` and `exit_code.txt` were captured from real ansible-core
2.21.6 with `bin/krikri-capture-case`.
