# #2711 - YAML inventory host vars outranked a host_vars file

- Issue: https://github.com/weirdbricks/krikri/issues/2711
- Class: inventory variable precedence (YAML inline host vars)

**What diverged.** A host's `vars:` mapping under `hosts:` in a YAML
inventory is the same layer as an INI inline host line, so a host_vars
file outranks it. krikri treated the already-present YAML value as higher
precedence.

**Fixture.** `inventory.ini/` is a directory holding `hosts.yml` (a YAML
inventory); `host_vars/web1.yml` beside the playbook sets the same key.
`expected.out` was captured from real ansible-core 2.21.6.
