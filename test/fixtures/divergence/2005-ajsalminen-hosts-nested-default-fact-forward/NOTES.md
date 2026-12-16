# ajsalminen.hosts: nested role-default chain loses the fact-read deprecation in check mode

- Issue: https://github.com/weirdbricks/krikri/issues/2005
- Role: `ajsalminen.hosts` (rocky host, round `logs___1795906053`, round29931776)
- Class: check-mode output gap - a missing `[DEPRECATION WARNING]` block

**What diverged.** In check mode real ansible printed two INJECT_FACTS_AS_VARS
blocks (1250 bytes of recap block) and krikri only one (813 bytes). The missing
one is Origin'd at the role's `defaults/main.yml:10:12` - the
`address: "{{ ansible_default_ipv4.address }}"` leaf of
`hosts_default_ipv4_hosts` - and is tripped while the `template` task renders
`hosts.j2`.

**Why.** `hosts.j2` loops `hosts_all_hosts`, itself
`"{{ hosts_default_hosts | union(hosts_additional_hosts) }}"`; each element is
`"{{ hosts_default_ipv4_hosts }}"`. So no leaf of any one container names a
fact: each only FORWARDS to the next value, and only the second container's
`address` leaf reads `ansible_default_ipv4`. Real templates a container's
leaves lazily in declaration order, so the read is attributed to that innermost
leaf's own declaration. krikri's static template-file probe scanned a container
for a leaf whose stored template names a fact itself and stopped when none did,
so the block never printed - in any mode, not only `--check` (krikri's plain
run missed it too).

**Fixture.** `roles/ajsalminen.hosts/` is the role tree from its Galaxy install
verbatim; only the play is adapted to localhost, and `flags.txt` keeps the run
in `--check` so /etc/hosts and /etc/hostname are never written. `expected.out`
was captured from real ansible-core 2.21.6 by `bin/krikri-capture-case`.

**Fix.** `TemplateActionPlugin#re_rendered_var_fact_origin` now walks a
container's leaves in declaration order: a leaf naming a fact reports its own
declaration, a leaf that only forwards recurses into the values it references.

`fakebin/ip` (reached through `env.txt`'s PATH) supplies the host's IPv4 default
route, so the case does not depend on the replay machine's network (issue #2952).
