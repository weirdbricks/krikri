# #2716 - host range expansion must follow ansible-core's expand_hostname_range

- Issue: https://github.com/weirdbricks/krikri/issues/2716
- Class: inventory parse (host range expansion)

**What diverged.** krikri matched only one `[...]` per entry with a single
greedy regex, so multiple ranges expanded only the LAST one, an empty begin
stayed literal, an empty range stayed literal instead of naming no host, and
invalid ranges silently became hostnames. Real expands the FIRST range, then
recurses on every result, and raises on the shapes it cannot expand.

**Verified shapes (ansible-core 2.21.6, `ansible-inventory --list`).**

| entry | real |
| --- | --- |
| `web[1:3]` | web1 web2 web3 |
| `db[a:c]` | dba dbb dbc |
| `db[01:03]node-[1:2]` | db01node-1, db01node-2, ..., db03node-2 (recursive) |
| `x[:2]` | x0 x1 x2 (empty begin is 0) |
| `x[2:]` | error: `host range must specify end value` |
| `h[01:3]` | error: `host range must specify equal-length begin and end formats` |
| `z[3:1]` | no host (empty range) |
| `x[1:5:2]` | x1 x3 x5 (third field is a stride) |
| `x[1:3:0]` | error: `range() arg 3 must not be zero` |
| `x[a:C]` | a..z then A..C (Python `string.ascii_letters` order) |
| `x[A:c]` | error: `host range must have begin <= end` |
| `x[1:a]` | error: `invalid literal for int() with base 10: 'a'` |

**Fixture.** INI entries covering the issue's repro (recursive multiple
ranges, empty begin, alpha range, an empty range) plus a stride. `expected.out`
was captured from real ansible-core 2.21.6; the sorted `groups['web']` shows
the 15 hosts and that `z[3:1]` contributes none.
