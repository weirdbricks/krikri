# #2233 - ansible-network.cloud_vpn: include_role args finalization

- Issue: https://github.com/weirdbricks/krikri/issues/2233
- Role: `ansible-network.cloud_vpn` v2.7.1 (round `logs___1796226765`)
- Class: output gap (failure message and its Origin chain)

**What diverged.** `tasks/load_responder_defaults.yaml` templates both `name:`
and `defaults_from:` from variables the play never defines
(`cloud_vpn_responder_provider_role`, `cloud_vpn_responder_provider`). Real
ansible finalizes the include_role args before it resolves the role, walking
them in SORTED key order, so it fails on `defaults_from` and prints the
three-link `[ERROR]` chain ("Task failed: Finalization of task args ... failed:
Error while resolving value for 'defaults_from': ...", each link with an
Origin). krikri rendered only the `name:` and handed it to the role loader,
which reported `The role 'undefined' was not found in: ...` instead.

**Fixture.** The role's `tasks/main.yaml`, `tasks/create_vpn.yaml`,
`tasks/load_responder_defaults.yaml` and `defaults/main.yaml` are copied
verbatim; nothing was trimmed away from the include chain that reaches the
failing task. Every other `include_tasks:` in those files is skipped by its own
`when:` (unset provider/provisioner vars), so the run stops at the
`include_role` under test before any task could touch a host.
