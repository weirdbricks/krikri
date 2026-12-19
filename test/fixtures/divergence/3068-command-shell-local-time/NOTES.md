# 3068 - command/shell report start and end in local wall time

- Issue: https://github.com/weirdbricks/krikri/issues/3068

## What diverged

`ansible.builtin.command` and `ansible.builtin.shell` record
`datetime.datetime.now()`, the target's local wall clock, in the registered
result's `start`/`end`. krikri used `Time.utc`, so under any non-UTC timezone
the registered timestamps were shifted (5 hours ahead under EST).

## Case

Runs the issue's `command: /bin/true` and `shell: /bin/true` tasks, then
checks each registered `start`/`end` against the process's own local wall
time with Python. `env.txt` pins `TZ=EST5` so the check is deterministic and
does not depend on the machine's timezone.

`expected.out` is `bin/krikri-capture-case`'s capture from ansible-core
2.21.6.
