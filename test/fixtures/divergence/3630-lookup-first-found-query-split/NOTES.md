# #3630 - first_found query split value type regression

- Issue: https://github.com/weirdbricks/krikri/issues/3630
- Class: tier 1 behaviour (wire type regression)

**What diverged.** #3618 fixed the first_found split rework; this case pins
that `query('first_found', <comma/semicolon string>)` keeps its native
list shape across set_fact, a direct debug msg, `to_json` and loop.

**Repro origin.** `/tmp/audit-lookups/ff-query-type`, `/tmp/audit-duplication/ff-q-comma`.

`expected.out` was captured with `bin/krikri-capture-case` from real ansible-core 2.21.6.
