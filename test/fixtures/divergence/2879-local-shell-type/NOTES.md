# `ansible_connection=local` ignores `ansible_shell_type`

- issue: https://github.com/weirdbricks/krikri/issues/2879
- reported against: krikri vs ansible-core 2.21.6
- task: a module invocation (`ansible.builtin.command`) on a local host

## What diverged

With `ansible_shell_type=nonsense` on the local host, real fails the task
before any module runs:

```
[ERROR]: Task failed: Could not find the shell plugin required (nonsense).
...
fatal: [localhost]: FAILED! => {"changed": false, "msg": "Task failed: Could not find the shell plugin required (nonsense)."}
```

krikri reported `ok`: its local transport execs the compiled plugin binary
directly, so there is no shell plugin to look up and the variable was ignored.

Real resolves `ansible_shell_type` verbatim against its shell plugin
FILENAMES (ansible/plugins/loader.py's `get_shell_plugin`, called from
`ConnectionBase.__init__` for every connection a task makes). The lookup is
case-sensitive and has no alias table, so `bash`, `zsh`, `dash` and `SH` fail
the same way - verified against 2.21.6: `ansible_shell_type=bash` prints
`Could not find the shell plugin required (bash).` `COMPATIBLE_SHELLS` only
matters when no type is given and an executable has to name the family.

## The fix this case pins

The executor now validates the effective `ansible_shell_type` where real
builds the connection (after `when:` and arg finalization, before the action
plugin runs), so an unresolvable value fails the task with real's wording -
including a `debug:` task, and the implicit Gathering Facts task. `sh` and the
unset/empty default still run.

`ansible_shell_executable=/nonexistent/shell_x` and
`ansible_remote_tmp=/nonexistent/...` still report `ok` here where real goes
UNREACHABLE trying to create a remote Python temp directory. Reproducing that
through a compiled-binary transport would be artificial (there is no remote
module payload and no remote temp tree); both settings are recorded as
deliberate no-ops in `KNOWN_MISSING.md`.

## Why the case pins the shell type in inventory.ini

`ansible_shell_type` is a PlayContext variable (`MAGIC_VARIABLE_MAPPING`), not
an `ansible.cfg` option, and the host var is the placement both engines resolve
identically. No module ever runs, so no interpreter pin or interpreter-
discovery warning is involved.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
