# #3617 - [defaults] pipelining selects the unreachable message lead

- Issue: https://github.com/weirdbricks/krikri/issues/3617
- Class: unreachable result wording

**What diverged.** ssh.py's `pipelining` option also comes from
`[defaults]`/`[connection]`/`[ssh_connection] pipelining` (and env), and
with it enabled a module exec carries stdin so ssh.py's 255 message uses
the `Data could not be sent to remote host "<host>". Make sure this host
can be reached over ssh: <stderr>` lead instead of `Failed to connect to
the host via ssh:`. krikri only read the vars/env layers, so an
ansible.cfg `pipelining = True` still printed the plain lead. Inventory
pins the interpreter so the first dial is the module exec, as real does.
