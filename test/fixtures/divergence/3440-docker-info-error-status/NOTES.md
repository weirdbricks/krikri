# 3440 - a failed /info fails the module

- Issue: https://github.com/weirdbricks/krikri/issues/3440
- Module: `community.docker.docker_container` (community.docker 5.2.1)
- Class: output text

## What real does (ansible-core 2.21.6)

When the daemon answers `/info` with a 500, real fails the task with the SDK's APIError text: `An unexpected Docker error occurred: 500 Server Error for http+docker://localhost/v1.43/info: Internal Server Error ("info broke")`.

## What krikri did

Before the fix a failed /info was swallowed as a plausible "no info" default and the task could succeed on invented values.

## Fixture

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`. The playbook starts a fake Docker daemon
(`start-daemon`/`fake-docker-daemon.py` in this directory, a unix-socket
HTTP server with a fixed route table; the same shapes the unit tests'
fake daemons serve) as its first task, then runs the docker_container
task against it. No real daemon is involved. The fake daemon detaches and
exits 30s after its last connection, so a replay leaves nothing behind.
