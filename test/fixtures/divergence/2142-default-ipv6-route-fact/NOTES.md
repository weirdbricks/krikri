# #2142 - GROG.fqdn skipped its /etc/hosts IPv6 line on an IPv6-routed host

- Issue: https://github.com/weirdbricks/krikri/issues/2142
- Role: `GROG.fqdn` (ubuntu), round round29935308
- Class: behavioural - `TASK [GROG.fqdn : Add entry to /etc/hosts (ipv6)]`
  ansible=[changed] krikri=[skipping]

**What diverged.** The role's IPv6 `/etc/hosts` task is gated on
`when: ansible_default_ipv6.address is defined`. On the round's host real
ansible ran it (cold: changed, warm: ok); krikri skipped it in both phases,
and the PLAY RECAP counters and the `INJECT_FACTS_AS_VARS` deprecation
warnings the task's own templating raises went with it.

**Why.** krikri hardcoded `ansible_default_ipv6` to `{}` for every host.
Ansible's `LinuxNetwork.get_default_interfaces` probes each family with
`ip route get` - for IPv6 the destination is `2404:6800:400a:800::1012`
(ipv6.google.com) - and only a host WITH an IPv6 default route gets a
populated fact: `gateway`/`interface`/`address` from that route,
`prefix`/`scope` from the default address's own inet6 line, and
`macaddress`/`mtu`/`type` from its device's sysfs files. krikri now gathers
that the same way (`FactsGatherer#parse_default_ipv6`).

**Fixture.** The role's task verbatim, except that its `dest` points at the
case's own `hosts` fixture (the role writes `/etc/hosts`, which a corpus case
may not mutate) and `fqdn_full`/`fqdn_short` are set to the role's defaults
for this inventory.

The divergence itself is host state, not play input: without an IPv6 default
route both engines produce `{}` and the task skips, so the recording would pin
nothing. `fakebin/ip` (reached through `env.txt`'s PATH) answers only that one
probe and delegates the rest to the real `ip`, so the transcript is the same on
every host while the fact - and therefore the task result - is the round's.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
