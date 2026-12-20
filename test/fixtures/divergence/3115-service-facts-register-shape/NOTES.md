# 3115 - service_facts' registered result carries no msg

- Issue: https://github.com/weirdbricks/krikri/issues/3115 (kpg campaign
  signature 00a7b66658c5)
- Modules: `service_facts`
- Class: tier-2 structured output (module result fields)

## What diverged

Real `ansible-playbook` 2.21.6 registers `service_facts`' result as
`ansible_facts`/`changed`/`failed` only - its `exit_json` passes no msg -
where krikri rode a "Gathered N service facts" msg onto every result. The
kpg campaign's `debug: var:` dumps of the register showed it at every
nesting level (the generated plays print the register inside hostvars and
ansible_delegated_vars too).

## Why

The plugin's own comment admitted "msg is krikri-only" - package_facts'
twin of the same msg was removed when its key order was pinned
(`test/integration/key_order_sweep2_test.cr`, "Ansible has NO msg key"),
but the service_facts copy survived and its test only asserted the first
four keys. Both now assert the full shape.

## Fixture

Minimal repro (a plain `service_facts: {}` + register key/msg probes; the
services themselves are host-dependent and not dumped). `expected.out`
captured from real ansible-core 2.21.6 with `bin/krikri-capture-case`.
