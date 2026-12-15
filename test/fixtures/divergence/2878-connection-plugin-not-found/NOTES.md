# #2878 - the connection-plugin-not-found block has no "Module failed." segment

- Issue: https://github.com/weirdbricks/krikri/issues/2878
- Confirmed against ansible-core 2.21.6

## What diverged

A task whose `ansible_connection` names no connection plugin fails in
TaskExecutor._get_connection, on the controller, before any module or action
exists. Real therefore prints the single task-level segment at the task's
Origin:

    [ERROR]: Task failed: the connection plugin 'nosuch_conn' was not found

krikri's fatal msg already matched, but the block routed through the generic
module-failure chain, so the header read
`Task failed: Module failed: Task failed: the connection plugin 'nosuch_conn' was not found`.

## Case

One localhost play whose ping task sets `ansible_connection: nosuch_conn`.
`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/2878-connection-plugin-not-found`.
