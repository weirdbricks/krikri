# 3441 - state=absent resolves nothing

- Issue: https://github.com/weirdbricks/krikri/issues/3441
- Module: `community.docker.docker_container` (community.docker 5.2.1)
- Class: output text

## What real does (ansible-core 2.21.6)

With `state: absent`, real never collects the parameters, so `container:nosuch` is not resolved and warns about nothing: the task is `ok`, no warning is emitted, and reading `r.warnings` errors identically on both engines (the result has no `warnings` key).

## What krikri did

Before the fix an absent run still resolved the named targets and warned, unlike real.

## Fixture

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`. The playbook starts a fake Docker daemon
(`start-daemon`/`fake-docker-daemon.py` in this directory, a unix-socket
HTTP server with a fixed route table; the same shapes the unit tests'
fake daemons serve) as its first task, then runs the docker_container
task against it. No real daemon is involved. The fake daemon detaches and
exits 30s after its last connection, so a replay leaves nothing behind.
