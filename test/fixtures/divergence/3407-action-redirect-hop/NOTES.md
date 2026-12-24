# #3407 - the action redirect chain gave up at tree-less collections

- Issue: https://github.com/weirdbricks/krikri/issues/3407
- Modules: `ansible.netcommon.grpc_config`, `ansible.builtin.ios`, `eos`
  (action-routing redirect hops only)
- Class: behaviour (playbook-load resolution / unavailable-module flow
  vs settle-through-the-hop)

**What diverged.** `CollectionIndex.action_chain_resolves?` returned nil
(undecidable) for any hop landing on a collection the capture kept routing
data only for - 91 of the 102 captured collections, including
ansible.netcommon, whose own `plugin_routing.action` redirect
(`grpc_config` -> `grpc`) lands on a captured action plugin. The module
chain already followed tree-less redirects; the action chain bailed
first. The verdicts stay undecidable everywhere the inventory and
redirects cannot prove the hop (e.g. ibm.qradar's `rule:` dead-ends at
`qradar`, yet real runs it through the shipped module), so only provable
hops settle. A proven action hop also settles an FQCN whose module chain
is undecidable (community.okd.k8s -> kubernetes.core.k8s_info, pinned by
the unit specs for `reference_resolves?` alongside the sonic hops, and
live-verified against real 2.21.6 by running the names: each runs its
target's action plugin).

**Why it matters.** An undecidable verdict rides the graceful
unavailable-module flow, so a `when:`-gated task real loads and skips
never registers as skipped against the collection it resolves to, and
the action-plugin import deprecations the hop's plugin carries never
print. Settling the hop makes both name spellings behave like real's
loader.

**Fixture.** Minimal hops only - each name is `when: false`, so real
loads and skips every task and only the load verdict is pinned; the
reached-task behaviour of each hop (grpc's connection-type refusal,
ios/eos's action failures) was verified live against ansible-core
2.21.6 separately. `expected.out` was captured from real ansible-core
2.21.6 with `bin/krikri-capture-case`.
