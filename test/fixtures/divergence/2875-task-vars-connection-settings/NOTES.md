# #2875 - a task's/block's own connection settings change the connection it dials

- Issue: https://github.com/weirdbricks/krikri/issues/2875
- Confirmed against ansible-core 2.21.6

## What diverged

Real resolves every ssh connection option through the plugin's variable
pipeline, so `ansible_user`/`ansible_ssh_user`, `ansible_host` (and
`ansible_ssh_host`) and `ansible_port` (and `ansible_ssh_port`) written in a
task's or block's own `vars:` change the endpoint that task connects to (task
vars > block vars > play vars > inventory). krikri honoured a task-level
`ansible_connection` but dialled the inventory user/address/port for every
other key.

The root cause was the legacy-alias synthesis: `ansible_ssh_user` and friends
were filled from the canonical spelling BEFORE the task's own `vars:` were
merged, so the stale inventory value sat in the alias, and the connection
ladder's legacy-spelling-first rule (issue #887) then preferred it. Real's
PlayContext.update_vars fills the aliases from the RESOLVED value after the
whole variable snapshot is assembled, so krikri now synthesizes at the same
point.

## Case

One ssh host whose `ansible_ssh_executable` is the `fakessh` stub: it echoes
the endpoint ssh was told to reach and exits 255, so each task's UNREACHABLE
line pins the user, address and port that were actually dialled. A
task-level canonical spelling, a task-level legacy spelling, a block-level
set, and an untouched inventory connection. `expected.out` is real
ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/2875-task-vars-connection-settings`.
