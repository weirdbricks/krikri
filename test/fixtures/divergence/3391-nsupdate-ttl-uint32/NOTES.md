# #3391 - nsupdate uint32 TTL, RFC 2181 high-bit TTLs and the success record shape

- Issue: https://github.com/weirdbricks/krikri/issues/3391
- Class: tier 1 behaviour plus output (TTL clamped/truncated to Int32 on the
  wire and in the result; successful result's `record` dict emitted as a
  JSON string; `failed: false` omitted; high-bit answer TTL not normalized)

**What diverged.**

- `ttl` was read into an Int32 and clamped to `Int32::MAX` by
  `int_param_value`, while the real module's `ttl` is a Python int packed
  into the RR's unsigned 32-bit TTL field. `ttl: 3000000000` therefore
  reached the wire and the result `record.ttl` as `2147483647`, and
  `ttl: 4294967295` was clamped as well.
- `NsupdateMessage::RR#ttl` and the plugin's TTL comparison were Int32, so an
  answer TTL with the high bit set (3000000000) was parsed as a negative
  Int32, where dnspython's wire reader treats it as 0 per RFC 2181. The real
  module's `ttl_changed` compares that 0.
- On success the plugin passed `record: result_obj.to_json` through
  `PluginResult`, which JSON-parsed the already-encoded string and emitted
  `record` as a JSON string instead of the module's dict. Real also leaves
  the module's `"failed": false` in the result dict, in the order
  `changed, failed, dns_rc, dns_rc_str, record`, while krikri omitted it.

**Fix.** `NsupdateMessage::RR#ttl`, `update_add` and the plugin's TTL paths
(including `@ttl`, `ttl_result`, `ttl_changed`, encoding and range checks)
are Int64; outgoing TTLs pack as uint32 and incoming high-bit TTLs normalize
to 0 as dnspython does. The success result passes the record hash directly,
sets `failed_flag: true` and the module's key order. The unused
`TYPES`/`TYPE_NAMES` tables and an unreachable `WireError` rescue in
`encode_values` were removed as part of the same audit.

**Fixture.** `fake-dns.py` is a tiny TCP DNS responder started by the
playbook on an ephemeral loopback port written into the scratch tree (so
parallel corpus shards cannot collide). It answers both existence probes
with NOERROR, returns `host.example.com A` with raw TTL 3000000000 on the
TTL query (which real reads as 0 per RFC 2181), and answers an UPDATE whose
added RR carries anything other than 3000000000 or 4294967295 with REFUSED
- a clamped Int32 TTL therefore fails even on the wire. The three tasks pin
a TTL above Int32::MAX being reported, the maximum uint32 TTL, and the
high-bit TTL answer matching `ttl: 0`.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 + community.general.
