# 2316 - githubixx.harden_linux

Issue: https://github.com/weirdbricks/krikri/issues/2316
Role: `githubixx.harden_linux` (ubuntu, round `logs___1796375226`)

## What diverged

The role's `Restart ssh` handler (`handlers/main.yml:6-15`) loops `stopped`
then `started` over `ansible.builtin.service: name=ssh`. Ansible reported
`changed` for both items; krikri reported `changed` for the stop and `ok` for
the start.

## Cause

Ubuntu 24.04 runs sshd socket-activated: `/usr/lib/systemd/system/ssh.socket`
declares `Accept=no` and `RequiredBy=ssh.service`, so it keeps listening
whether or not ssh.service runs. The service module reads `systemctl show
ssh` and acts on that unit's `ActiveState` alone - after the stop the start
item reads `inactive`, runs `systemctl start ssh`, and reports `changed`.

krikri read the same `inactive` ActiveState, then treated a listening
`ssh.socket` as "already started" and reported `ok`. That shortcut came from
issue #2285 (`lean_delivery.jenkins_slave`), where a unit that really was up
had been read as stopped; a listening socket cannot tell the two apart, and
Ansible never asks the socket at all. It is gone: `state: started` now acts on
ActiveState exactly as Ansible does.

## Fixture

`playbook.yml` runs the handler's loop verbatim, leaving out only its
`notify`/`listen` plumbing and running the loop as a task so the second item
runs at all. `bin/systemctl` is the case's systemctl double: it reports Ubuntu
24.04's `LoadState`/`TriggeredBy` for `ssh`, keeps `ssh.service`'s ActiveState
in a marker file so the `started` item sees the state the real stop left
behind, and keeps answering `is-active` the way a listening socket does.
Nothing on the machine is touched - the double never reaches real systemd.
