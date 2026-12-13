# 2229 - claranet.redis config loop under --check

Issue: https://github.com/weirdbricks/krikri/issues/2229 (round 29936999,
`claranet.redis`, ubuntu, krikri 0.9.3387).

## What diverged

`tasks/server.yml`'s "ensure redis conf is set without password" is a
`community.general.redis` loop over the role's `_redis_conf_final` map.
krikri had no such module, so it dropped the whole task ("uses
unimplemented plugin: community.general.redis"), printed one `skipping:`
per item plus a bare task-level `skipping:`, counted `skipped=7` where
real counted `skipped=6`, and exited 4 against real's 0. Real Ansible ran
the module and answered `ok` for each key already set on the instance,
`--check` included.

## What this case replays

The role's task YAML is copied verbatim (name/loop/`when`), with the
role's own `login_host`/`login_port` kept and the port moved to 6399 so a
real redis on the default port cannot be involved.

The transcript needs a live redis to show the `ok` answers, so the case
ships two helpers, both addressed case-relatively:

- `fake_redis.py` - a RESP server seeded with the role's `_redis_conf_final`
  values (all matching, except `maxmemory`, left stale so the loop pins the
  changed-vs-unchanged split and the check-mode no-write too). Started and
  killed by the case's own `check_mode: false` tasks, since `shell:` does
  not run under `--check`.
- `pylib/redis/__init__.py` - a minimal redis-py stand-in, put on the
  module process's `PYTHONPATH` by the task's `environment:`. The replay
  machine has no redis-py (the round host installed it as
  `python3-redis`), and without it real Ansible's module fails at import
  instead of reaching the CONFIG GET this case is about. It speaks the
  same RESP commands redis-py would, and its `ConnectionError` text is
  redis-py's own.

## Expected outcome

`--check`: 12 `ok` items and one `changed` (`maxmemory`), `ok=4
changed=3`, exit 0. The recording is real ansible-core 2.21.6's own
transcript (`bin/krikri-capture-case`).
