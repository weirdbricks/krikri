# mrlesmithjr.rabbitmq: rabbitmq_plugins task fatals on a host with no RabbitMQ

- issue: #2228 (https://github.com/weirdbricks/krikri/issues/2228)
- role: mrlesmithjr.rabbitmq (rocky, round `logs___1796217467/mrlesmithjr_rabbitmq`)
- phase: cold and warm (both `compare_cold.diff` / `compare_warm.diff`)
- task: `roles/mrlesmithjr.rabbitmq/tasks/rabbitmq_plugins.yml:2`
  (`rabbitmq_plugins | installing plugin(s)`)
- divergence: task results differ: ansible=[fatal] krikri=[skipping], the play
  continues on the krikri side (20 blocks vs 9), recap `failed=1 skipped=3`
  vs `failed=0 skipped=12`, exit codes 2 vs 4.

## What diverged

The role includes `tasks/rabbitmq_plugins.yml` (its own default
`rabbitmq_plugins: "rabbitmq_management"` satisfies the include's
`when: rabbitmq_plugins is defined`, and `| length > 0` is true for that
string). The task runs `community.rabbitmq.rabbitmq_plugin`, which real
ansible executes from the collection the round hard-links beside `site.yml`.
Its `RabbitMqPlugins.__init__` calls
`get_bin_path("rabbitmq-plugins", required=True)` before any plugin work, so
on a host without a RabbitMQ install the task fails:

```
fatal: [testhost]: FAILED! => {"changed": false, "msg": "Failed to find required executable \"rabbitmq-plugins\" in paths: ..."}
```

That drops the host out of the play (real exit 2).

krikri had no `community.rabbitmq.rabbitmq_plugin` plugin (the port was
removed in #1753 as a narrowly-scoped port), so the task took the graceful
unavailable-module skip - `skipping:`, exit 4 with
`Task 'rabbitmq_plugins | installing plugin(s)' uses unimplemented plugin:
community.rabbitmq.rabbitmq_plugin` - and the play carried on to every later
task (clustering, vhosts, users), so the whole rest of the transcript
diverged too.

## Fix

`plugins/rabbitmq_plugin.cr` is a probe-only port, the same shape as
`zypper` (issue #1850) and `podman_container` (issue #1156): the
AnsibleModule argument validation (required `names`, the `new_only` bool, the
`state`/`broker_state` choices, unsupported params last) and main()'s
`get_bin_path("rabbitmq-plugins", required=True)` probe, including the
`prefix:` branch that skips the probe and fails with the module's own
`No binary folder in prefix ...` when the tree has no `bin/` or `sbin/`.
Everything after a successful probe (listing and enabling/disabling plugins)
is unported - see KNOWN_MISSING.md.

## Case adaptations

- `playbook.yml` is the play krikri-role-tester generates, only adapted to
  localhost (`gather_facts: false`, since the failing task needs no facts and
  the 2.21.6 Gathering Facts block is a separate divergence), with the role's
  own `defaults/main.yml` value for `rabbitmq_plugins` set as a play var.
- `roles/mrlesmithjr.rabbitmq/tasks/main.yml` is the role's task file trimmed
  to the one include the failing task comes through (the role's
  Debian/RedHat/Fedora includes install rabbitmq-server, which a corpus case
  may not do).
- `tasks/rabbitmq_plugins.yml` is the role's task file verbatim except for
  `become: true`, dropped so the task runs as the unprivileged capture/replay
  user (the round ran the role as root). The module fails its probe before
  anything needs privilege.
- `inventory.ini` pins the interpreter on the `[local]` host, the placement
  both engines read alike.
- `expected.out` is a real ansible-core 2.21.6 capture
  (`bin/krikri-capture-case`, exit 2). The message names the PATH searched,
  and the capture tool pins that to the standard system directories, so the
  recording is machine-independent.
