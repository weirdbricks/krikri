# #3618 - items/cartesian did not treat a tuple term as a list

- Issue: https://github.com/weirdbricks/krikri/issues/3618
- Class: tier 1 behaviour (wrong result)

**What diverged.** `query('items', (1, 2))` and `query('cartesian', (1, 2), 'a')` did not flatten/spread the tuple term in the krikri-jinja lookup arm: the tuple stayed one element instead of yielding `[1, 2]` / `[[1, "a"], [2, "a"]]`.
**Repro origin.** `/tmp/audit-lookups/items-tuple`, `/tmp/audit-lookups/items-tuple-routes`, `/tmp/audit-lookups/cartesian-tuple`.

`expected.out` was captured with `bin/krikri-capture-case` from real ansible-core 2.21.6.
