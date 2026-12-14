# #2827 - a local directory copy must not stage its src over SSH

- Issue: https://github.com/weirdbricks/krikri/issues/2827
- Module: `ansible.builtin.copy`
- Class: behaviour (local transport, and check mode)

## What diverged

`copy:` with a directory `src:` always went through
`TaskExecutor#stage_directory_copy_source`, which SCP'd the whole tree to
`<user>@<host>:<scratch>` before the copy module ran. That happened even
when the play used `connection: local` (or the implicit localhost), and
even under `--check`. Real ansible's copy action plugin only transfers
through the connection plugin when the target is remote; on a local
connection the copy module already runs on the controller, so `src:` is
read where it is.

The pre-fix behavior on a host whose localhost:22 accepts TCP but never
completes a handshake was a playbook that hung until the 120s deadline.
Under `--check` real ansible reports `changed` for a directory copy
without transferring anything, so staging there is wrong as well.

The corpus case pins two tasks on an explicit `ansible_connection=local`
host: a real directory copy, and a per-task `check_mode: true` directory
copy. `test/integration/copy_local_directory_no_staging_test.cr` pins the
transport decision separately: it points `ansible_ssh_executable` at a
sentinel that records its own invocation, so a local directory copy (run
or check mode) fails the test if it spawns ssh/scp at all.
