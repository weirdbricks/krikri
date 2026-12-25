# 3441 - container:<name> warn-once

- Issue: https://github.com/weirdbricks/krikri/issues/3441
- Module: `community.docker.docker_container` (community.docker 5.2.1)
- Class: output text

## What real does (ansible-core 2.21.6)

Three options (`ipc_mode`, `network_mode`, `pid_mode`) naming one missing `container:nosuch` target produce exactly one warning, `Cannot find a container with name or ID "nosuch"`, both in the module result's `warnings` and as the single `[WARNING]` line. Real looks each option's target up on its own while collecting parameters, but the module warn store and Display both drop an identical message, so one target warns once however many options name it.

## What krikri did

Before the fix each option warned separately, giving three identical warnings in the result.

## Fixture

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`. The playbook starts a fake Docker daemon
(`start-daemon`/`fake-docker-daemon.py` in this directory, a unix-socket
HTTP server with a fixed route table; the same shapes the unit tests'
fake daemons serve) as its first task, then runs the docker_container
task against it. No real daemon is involved. The fake daemon detaches and
exits 30s after its last connection, so a replay leaves nothing behind.
