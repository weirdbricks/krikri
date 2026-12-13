# #2713 - constructed plugin: compose ran after groups/keyed_groups

- Issue: https://github.com/weirdbricks/krikri/issues/2713
- Class: inventory plugin (`constructed` transformation order)

**What diverged.** Real ansible's `Constructable` sets `compose:` vars first,
re-reads host vars, then applies `groups:` and `keyed_groups:` - the
documented pattern of grouping on a composed var. krikri ran compose last,
so `has_fruit` was never created and `keyed_groups` rendered
`<prefix>_undefined` for every host (and a genuinely undefined key such as
`made: missing_var` was materialized on the host as the literal text
`"undefined"`). `apply_constructed_options` now runs compose first, and the
compose/keyed-group paths use the typed `evaluate_or_undefined` so a real
miss is skipped instead of becoming a value.

**Fixture.** `inventory.ini/` is the directory inventory (00-hosts.ini +
constructed config 01-constructed.yml); the playbook prints the host, the
composed `fruit` and `group_names`. `expected.out` was captured from real
ansible-core 2.21.6.
