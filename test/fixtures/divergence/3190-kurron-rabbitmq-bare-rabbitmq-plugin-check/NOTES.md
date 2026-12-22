# kurron.rabbitmq: bare rabbitmq_plugin task skipped under --check

- Issue: https://github.com/weirdbricks/krikri/issues/3190
- Role: `kurron.rabbitmq` (ubuntu, round `logs___1797916668/kurron_rabbitmq`)
- Class: check-mode task results / exit code (`--check`)

## What diverged

`kurron.rabbitmq` writes the bare `rabbitmq_plugin:` spelling. Real
ansible-core 2.21.6 resolves it through `ansible_builtin_runtime.yml`'s
builtin-runtime redirect onto `community.rabbitmq.rabbitmq_plugin` and runs
the module, whose `get_bin_path("rabbitmq-plugins", required=True)` probe
fails the task on a host without RabbitMQ (exit 2). krikri's
`MODULE_SEARCH_COLLECTIONS` lacked `community.rabbitmq`, so the bare name
was unresolvable, the task was reported `skipping:` and the play carried on
to later tasks (`Fix enabled_plugins file permissions`, `Install firewalld`,
...), ending in exit 4.

## Fix

`community.rabbitmq` is now in `MODULE_SEARCH_COLLECTIONS`, so bare
`rabbitmq_plugin:` resolves to the ported plugin like its FQCN spelling
already did since #2228/#2631.

## Case adaptations

- `playbook.yml` is the round's play adapted to localhost (`gather_facts:
  false` because the failing task needs no facts), with the role's own
  `rabbitmq_install: true` default set as a play var.
- `roles/kurron.rabbitmq/tasks/main.yml` is the role's task file trimmed to
  the one failing task, with `become: yes` dropped so it runs as the
  unprivileged capture/replay user. The module fails its probe before
  anything needs privilege.
- `flags.txt` pins `--check`; `inventory.ini` pins the interpreter on the
  `[local]` host.
- `expected.out` and `exit_code.txt` are a real ansible-core 2.21.6 capture
  (`bin/krikri-capture-case`, exit 2).
