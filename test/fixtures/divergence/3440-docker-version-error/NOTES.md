# 3440 - a failed /version probe fails instead of assuming API 1.41

- Issue: https://github.com/weirdbricks/krikri/issues/3440
- Module: `community.docker.docker_container` (community.docker 5.2.1)
- Class: output text

## What real does (ansible-core 2.21.6)

When `/version` answers 500, real fails at connect: `Error connecting: Error while fetching server API version: 500 Server Error for http+docker://localhost/version: Internal Server Error ("version broke")`.

## What krikri did

Before the fix the version probe's failure was replaced by a guessed "1.41" API version and the run continued against the wrong API.

## Fixture

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`. The playbook starts a fake Docker daemon
(`start-daemon`/`fake-docker-daemon.py` in this directory, a unix-socket
HTTP server with a fixed route table; the same shapes the unit tests'
fake daemons serve) as its first task, then runs the docker_container
task against it. No real daemon is involved. The fake daemon detaches and
exits 30s after its last connection, so a replay leaves nothing behind.
