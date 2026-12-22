# galaxyproject.rabbitmq: Remove RabbitMQ users (check mode)

- issue: #3222
- role: galaxyproject.rabbitmq (rocky, round `logs___1797976317/galaxyproject_rabbitmq`)
- phase: check (`--check`)
- task: `Remove RabbitMQ users`
- divergence: krikri's transcript carried one extra line after the recap,
  `Task 'Remove RabbitMQ users' uses unimplemented plugin:
  community.rabbitmq.rabbitmq_user`, and the run exited 4 where ansible
  exited 0. Every task line, the recap counters and the deprecation warning
  already matched.

## What diverged

The role's users task uses `community.rabbitmq.rabbitmq_user`, which builds
its `AnsibleModule` with `supports_check_mode=False`. Under `--check`,
ansible-core's `basic.py` answers the task with a plain skip (`remote module
(community.rabbitmq.rabbitmq_user) does not support check mode`, shown only
with `-v`) before the module body does anything - real never touched RabbitMQ,
and its exit code stayed 0.

krikri ports no `rabbitmq_user` module, so the task took the unavailable-module
skip, which prints exactly the same `skipping:` lines - but the skip also
registered the module in `reachable_unavailable_modules`, so the run ended with
the `uses unimplemented plugin` line and exit 4 for work real never did either.

The fix adds both spellings (`rabbitmq_user` and
`community.rabbitmq.rabbitmq_user`) to
`UNAVAILABLE_MODULES_WITHOUT_CHECK_MODE`, so under `--check` the task stays
silent and the run exits 0; outside `--check` the exit-4 accounting is
unchanged.

## Case adaptations

- `playbook.yml` is the play krikri-role-tester runs for the role, adapted to
  localhost. `gather_facts: true` is kept because the role's `rabbitmq_node`
  default reads facts.
- `roles/galaxyproject.rabbitmq/defaults/main.yml` is verbatim from the
  1.0.1 role. `tasks/main.yml` is the role's `tasks/users.yml` verbatim: the
  role's other task files install packages and configure services, which a
  localhost capture must not do.
- `flags.txt` pins `--check`; `inventory.ini` pins the interpreter on the
  `[local]` host.
- `expected.out` is a real ansible-core 2.21.6 transcript captured with
  `bin/krikri-capture-case` (exit 0).
