# #2631 - kpg rabbitmq_plugin under --check

- Issue: https://github.com/weirdbricks/krikri/issues/2631
- Rows: `kpg___1795491005-check` (check-mode half of the pair; the real-mode
  transcript is `2631-rabbitmq-plugin-cli`)
- Class: behaviour / structured output - check mode

**What this pins.** `community.rabbitmq.rabbitmq_plugin` declares
`supports_check_mode=True`, so real RUNS the module under `--check` and
reports the change it would make. `RabbitMqPlugins._exec(args,
force_exec_in_check_mode=False)` is the whole gate: in check mode NOTHING
reaches `rabbitmq-plugins` unless the caller forces it, and the only caller
that forces is `get_all` (`list -E -m`). So under `--check` real:

- lists the enabled plugins for real, and computes `enabled`/`disabled` and
  `changed` from that listing;
- never runs `enable`/`disable`;
- therefore still fails when the LISTING fails, and cannot fail because an
  enable/disable would have failed.

The probe-only port this module used to be diverged on all of it (a plain
`ok` with no listing and no keys), and a plugin that "skips itself in check
mode" the way most modules do would diverge on the listing and on `changed`.

**Fixture.** The same fake `rabbitmq-plugins` as the real-mode case, with
`flags.txt` (`--check`) and `inventory.ini` deciding the invocation. The
`enable`-is-configured-to-fail task (`KRIKRI_RMQ_ENABLE_RC`) is the check-mode
proof: it SUCCEEDS here (its real-mode twin is `2631-rabbitmq-plugin-cli`'s
`t13`, which fails), while the task after it still fails on a broken listing.

The invocation log is read with `ansible.builtin.slurp` and dumped with
`b64decode`, because `ansible.builtin.command` skips itself under `--check` -
the recorded log shows one `list -E -m` per task and nothing else.

**Collection release.** community.rabbitmq 1.6.0, krikri's pin; see the
real-mode case's NOTES.md.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
