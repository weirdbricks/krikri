# 2577 - ansible.posix.firewalld: thing values, port parsing, present/absent guard

- Issue: https://github.com/weirdbricks/krikri/issues/2577
- Module: `ansible.posix.firewalld` (round target ansible.posix 2.1.0,
  ansible-core 2.21.6)
- Class: module-body value semantics, parameter parsing and message
  composition on the non-permanent (runtime) path

## Where the audit started

The stats DB attributes 8 of 58 firewalld playbook rows (13.8%) to
divergence. All eight are already closed and none is still reproducible on
current main: #1300/#1301 were a **seboolean** line in the same multi-task
playbook (misattributed, `kpg_playbook.module` is the lead module), #1625
and #1626 were the icmp-block list probe and its context-msg tail (fixed by
0.9.2983/0.9.2984), #1816 was `firewalld_info`'s ignored-zones set order
(case 2621). Re-deriving the module against real 2.21.6 still found seven
module-body divergences the generator's playbook shapes never exercised.

## How real is compared without a daemon

`ansible.posix.firewalld` never shells out: it drives a running firewalld
over D-Bus through the `firewall` python bindings. `stub/firewall` is that
daemon's stand-in (`FirewallClient`, `FirewallClientZoneSettings`,
`Rich_Rule`, `firewall.config.VERSION`, `firewall.errors.FirewallError`),
the same approach case 2621 uses for `firewalld_info`; `pywrap` pins both
engines to it. `fakebin/firewall-cmd` answers the CLI calls krikri makes,
and **both read and write the same `fake-state.json`**, so the real module
and krikri operate on one daemon state and a second task sees the first
one's change. Every mutation the real module performs is a D-Bus call into
the stub, not a host change; `permanent: false`/`immediate` keeps every task
on the runtime path, which never touches `/etc/firewalld`.

`expected.out` for this case and its `--check` sibling were captured with
`bin/krikri-capture-case` from ansible-core 2.21.6 + ansible.posix 2.1.0.

## Divergences fixed (each byte-verified against the stub-driven real run)

1. **`masquerade`/`forward`/`icmp_block_inversion` value semantics.** Real
   derives the transaction's desired state from the value, not from
   `state` alone: `expected_state = 'enabled' if (desired_state ==
   'enabled') == <value> else 'disabled'`. So `masquerade: false, state:
   enabled` *removes* masquerade ("Removed masquerade from zone public")
   and `state: disabled, masquerade: false` *adds* it (a double negative);
   krikri treated the value as a no-op flag and always enabled for
   `enabled`. `forward: false` and `icmp_block_inversion: false` behave the
   same way.
2. **The `icmp-block-inversion` detail line.** Real's main() appends
   `Changed icmp-block-inversion %s to %s` with the *Python bool* of the
   user's value and the user's state (`True`/`False`, not the derived
   expected state); krikri emitted only the context msg. Pinned by the
   `False, enabled` case, which real prints as "False to enabled" while
   disabling.
3. **`port:` is stripped as a whole and split on every `/`.** Real does
   `port.strip().split('/')`; krikri used the raw value, so `' 8080/tcp '`
   registered "Changed port  8080/tcp  to enabled" and probed/added a
   padded port. A value with no `/` and a value whose protocol is empty
   (`'8080/'`) fail `improper port format (missing protocol?)`; krikri had
   no such validation and silently wrote a protocol-less port.
4. **A second slash crashes the module.** `'8081/tcp/udp'` raises Python's
   unpack `ValueError`, which AnsibleModule reports as
   `Task failed: Module failed: too many values to unpack (expected 2)`
   (registered with `exception: "(traceback unavailable)"`); krikri split
   with a limit and succeeded.
5. **An empty `port_forward:` list crashes.** Real indexes `[0]` after the
   `len > 1` check, so `[]` is `list index out of range`; krikri returned
   an idempotent no-op. `port`/`proto`/`toport` are also checked before the
   present/absent guard, so a missing key wins over that error.
6. **The present/absent guard uses Python truthiness, not key presence.**
   Real's `modification = any([...])` makes `service: ''`,
   `masquerade: false` and `forward: false` *not* a "thing"; those tasks run
   their own (for a string thing, no-op) transaction and then the zone
   transaction, whose immediate-mode failure is the reported message
   ("Zone operations must be permanent..."). Krikri rejected them up front
   with "absent and present state can only be used in zone level
   operations".
7. **Validation order.** Real validates `offline`/`permanent`/`immediate`
   *before* it resolves the default zone and before it parses `port`/
   `port_forward`; krikri resolved the zone first, so a daemon-less host
   with no derivable default zone reported krikri's own "missing required
   argument: zone" instead of real's "firewall is not currently running,
   unable to perform immediate actions without a running firewall daemon".
   Pinned by `2577-firewalld-offline-validation`.

A falsy thing that does reach the zone transaction keeps its accumulated
context msgs and takes the zone transaction's `changed`, which is what
real's `msgs` concatenation and last-writer `changed` do; the offline note
is now appended once, not once per finalize.

## Fixture

`playbook.yml` runs 44 firewalld tasks, each followed by a register dump, over one fake daemon state: fresh
and idempotent service/port/protocol/source/icmp-block/interface/rich-rule/
port_forward changes, removes, both bool polarities of the three
`type: bool` things, the undefined-service and undefined-icmp-type failures
(with real's `/etc/services` hint and context-msg order), the present/absent
guard for truthy and falsy values, malformed ports and port_forwards, and
the argspec failures that precede the module body (dict `port_forward`,
non-int `timeout`, invalid `target`). The `-check` sibling replays the same
playbook under `--check`; the check-mode exits (changed with no msg, before
any mutation) are identical.

`fake-state.json` is the initial daemon state each engine's scratch copy
starts from (public/trusted/work zones with services, ports, protocols,
sources, interfaces, icmp blocks, masquerade/forward/inversion flags and one
forward port). `fakebin/firewall-cmd` and `stub/firewall/client.py` each
derive that path from their own location, so neither needs an env var.

## Residual (live-only)

Permanent changes write `/etc/firewalld/zones/<zone>.xml`, so the
permanent-mode shapes (zone create/delete, target set/reset, interface moves
between zones, the offline note's placement after a real write) and
daemon-owned wording (`ZONE_ALREADY_SET`, `INVALID_ZONE`, rich-rule
canonicalization through `Rich_Rule`, the upper-cased MAC source that makes
Ansible's list membership non-idempotent where krikri's `--query-source`
normalizes it, a `timeout:` rule expiring) need a real firewalld daemon.
They are recorded in `test/fixtures/divergence/live/cases.txt` under 2577.
