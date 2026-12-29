# #3617 - ansible_ssh_use_tty false must omit ssh -tt

- Issue: https://github.com/weirdbricks/krikri/issues/3617
- Class: ssh option precedence

**What diverged.** ssh.py's `use_tty` option (`ansible_ssh_use_tty`,
`ANSIBLE_SSH_USETTY`, `[ssh_connection] usetty`) defaults true and skips
the `-tt` caller arg when false. krikri always passed `-tt` to raw
commands. The stub prints `ARG:-tt` when it receives the flag; real's
transcript has no such line.
