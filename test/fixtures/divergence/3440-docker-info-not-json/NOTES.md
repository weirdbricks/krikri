# 3440 - a /info body that is not JSON

- Issue: https://github.com/weirdbricks/krikri/issues/3440
- Module: `community.docker.docker_container` (community.docker 5.2.1)
- Class: output text

## What real does (ansible-core 2.21.6)

When `/info` answers 200 with a non-JSON body, real fails with requests' decode-error wording via its RequestException handler: `An unexpected requests error occurred when trying to talk to the Docker daemon: Expecting value: line 1 column 1 (char 0)`.

## What krikri did

Before the fix the undecodable body was swallowed into the same "no info" default as a failed request.

## Fixture

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`. The playbook starts a fake Docker daemon
(`start-daemon`/`fake-docker-daemon.py` in this directory, a unix-socket
HTTP server with a fixed route table; the same shapes the unit tests'
fake daemons serve) as its first task, then runs the docker_container
task against it. No real daemon is involved. The fake daemon detaches and
exits 30s after its last connection, so a replay leaves nothing behind.
