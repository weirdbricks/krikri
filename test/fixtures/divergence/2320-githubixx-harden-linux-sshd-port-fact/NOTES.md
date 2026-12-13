# 2320 - githubixx.harden_linux

Issue: https://github.com/weirdbricks/krikri/issues/2320
Role: `githubixx.harden_linux` (ubuntu, round `logs___1796375226`)

## What diverged

In check mode the role's `Register sshd port fact` task
(`tasks/sshguard.yml:17-21`) failed real ansible with exit code 2 and
`object of type 'list' has no attribute 1`; krikri reported `ok`, included
the next task and finished with exit code 0.

## Cause

`harden_linux__ssh_port_tmp` comes from the `shell` task above it, which a
`--check` run skips with `"stdout": ""`. `''.split()` is an empty list, so
`[1]` runs past its end - ansible's Jinja turns that into an Undefined
carrying the hint "object of type 'list' has no attribute 1", and the
value's finalization for `set_fact` fails.

krikri only diagnosed an out-of-range list index when the bracket ENDED the
expression, so the role's `| trim` after it hid the miss and the value
rendered as the lenient "undefined" sentinel. The subscript is what fails,
not the filter: ansible-core 2.21 propagates the undefined marker through
every filter whose plugin does not accept markers, so `| trim`/`| string`
leave the failure in place while only a tolerant filter (`| default(...)`,
`| d(...)`, `| type_debug`) answers the miss.
`bracket_index_failure_message` now hands its bracket walks the value part
of the chain when no tolerant filter can consume the miss, and keeps the
chain's head lenient otherwise (live-verified against ansible-core 2.21.6
for `| trim`, `| string`, `| trim | default(...)` and
`| default(...) | trim`).

## Fixture

`playbook.yml` is the role's `tasks/sshguard.yml` down to the failing task,
copied verbatim; the role's preceding `Install sshguard package` task is
left out because it needs a real host and is not part of the trigger.
`--check` (in `flags.txt`) is what makes the `shell` skip, so the case must
be replayed in check mode - a real run has a non-empty stdout and succeeds
on both engines.
