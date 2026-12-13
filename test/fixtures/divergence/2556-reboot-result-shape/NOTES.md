# #2556 - reboot: the result dict a role registers, and the local refusal's action name

- Issue: https://github.com/weirdbricks/krikri/issues/2556
- Class: controller-side action plugin result shape (registered dict) and
  error text, not a module body
- Engine target: ansible-core 2.21.6

The round directory that produced the divergence is pruned and no verbatim
role YAML survived, so `playbook.yml` carries the reboot task shapes the round
hit, adapted only to run against localhost:

- A handler-style bare `reboot:` with `register:` + `debug:`, the shape whose
  registered result a role reads (`rv.elapsed`, and a `rv.reboot`/`rv.msg`
  check after a failure).
- The FQCN `ansible.builtin.reboot:` spelling of the same task, to pin the
  action name real puts in the local-connection refusal message.
- A task-level check-mode reboot over a non-local host (check mode returns
  before the action plugin touches the connection), the one result-dict path
  that needs no real reboot to reach.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6. The reboot paths that need a live target (successful
reboot, failed boot-time read, rejected shutdown command) cannot run in the
in-process corpus without rebooting the machine; their dict shapes are pinned
by `test/integration/reboot_elapsed_test.cr` against a fake `ssh`, and were
live-verified against 2.21.6 through a non-local connection that faked the
boot-id/reboot/test-command probes:

- success: `{changed: true, elapsed: <n>, failed: false, rebooted: true}`, with
  no `msg` key, so the old invented "Reboot complete" diverged.
- check mode: `{changed: true, elapsed: 0, failed: false, rebooted: true}`, with
  no `msg` key.
- failed boot-time read: `{changed: false, failed: true, msg: ..., reboot: false}`.
  The key is the misspelt `reboot`, not `rebooted`, and there is no
  `elapsed`/`start`.
- rejected shutdown command: `{changed: false, elapsed: 0, failed: true, msg: ...,
  rebooted: false, start: "<UTC ISO-8601>"}`. The failure dict keeps
  perform_reboot's `start` stamp.
- boot-time-check timeout (the boot id never changes): `{changed: false,
  elapsed: <n>, exception: ..., failed: true, msg: "Timed out waiting for last
  boot time check (timeout=2)", rebooted: true}`. There is no `reboot` and no
  `start` key; `elapsed` is wall-clock and differs per run.

Also verified live: a real (non-check) run rejects the `_sec` argument
spellings (`Invalid options for ...: pre_reboot_delay_sec,...`) before the
action body reads them, and check mode returns before that validation. They
are never a value source, so krikri must not honor them.
