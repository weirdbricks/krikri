# 2302 - buluma.debug: `debug: var: vars`, the ssh session env it dumps

- Issue: https://github.com/weirdbricks/krikri/issues/2302
- Role: `buluma.debug` (rocky, over ssh - the podman backend's default)
- Task: `buluma.debug : Show vars` - `ansible.builtin.debug: var: vars`
- Round: `krikri-role-tester/logs___1796343949/buluma_debug` (the verification
  round for #2291; #2284/#2287/#2290/#2291 fixed everything else the same
  dump showed)

## What diverged

The role dumps the whole variable scope, so every gap in the fact/var set
lands in one transcript. What was left after #2291 was the session env
`ansible_env` reports - three entries of it:

- `_`: real `"/usr/bin/python3.12"` - the interpreter its shell chain
  leaves - against krikri's `"/var/tmp/.krikri-playbook-root-<hex>/plugins/facts"`,
  the plugin binary this transport execs.
- `SSH_TTY`: real `"/dev/pts/0"`, sshd's device for the `ssh -tt` session
  its module exec ran in; krikri had no entry at all, its channel carries
  no pty.
- `TERM`: real `"xterm-256color"` against krikri's `xterm-ghostty`.
  Nothing in ansible reads TERM from the controller's env: ssh puts the
  effective `SetEnv TERM=` of the ssh_config chain into its pty request
  (this controller's `Host *` block sets it), and only the TERM env when
  the config sets none.

Each is stable per engine (both rounds the issue quotes showed the same
shapes), so none of them is run-to-run noise: they say what session each
engine presents to the role, and a role can read them.

## What the fix does

- `_` is reported as what real's shell chain leaves. That is the
  interpreter when the target's `/bin/sh` rewrites `_` (bash, the RHEL
  family's) and the constant `/bin/sh` when it does not (dash, Debian and
  Ubuntu) - live-verified against ansible-core 2.21.6 on both: rocky 9's
  dump printed `/usr/bin/python3.12`, ubuntu 24.04's `/bin/sh`.
- `SSH_TTY` is reported as the device of the pty this process manufactures
  for itself (the same one a `/dev/tty` reader already gets, see
  `ControllingTty`), and only when real's session would have a pty at all:
  `ssh -tt` is skipped under pipelining, where real's session has neither
  SSH_TTY nor a pty TERM.
- `TERM` comes from `ssh -G`'s resolved `SetEnv TERM=` when the
  controller's ssh_config sets one, and from the controller's own TERM
  otherwise.

## What the case asserts

The issue's own task cannot be pinned verbatim, and its session half
cannot be replayed in-process at all: the corpus runs playbooks against
localhost, and `ansible_connection=local` has no sshd, no pty and no
`ssh -tt` chain. The fix was verified against real ansible over ssh
(rocky and ubuntu podman guests, with and without pipelining) instead.

What is left for the corpus is the boundary the same task can pin: a LOCAL
target keeps its own session env - real reports neither an ssh `_` nor
SSH_TTY there, and krikri must not fabricate them either. That is the
half of this fix a later change would silently break by applying the
remote session unconditionally (issue #1728 is the pty precedent).

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
