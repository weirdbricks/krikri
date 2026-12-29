# #3618 - wantlist= followed literal 'true' instead of Python truthiness

- Issue: https://github.com/weirdbricks/krikri/issues/3618
- Class: tier 1 behaviour (wrong result/error)

**What diverged.** In the hand-rolled arm `wantlist=` only kept list form for the literal text `wantlist=true`, so `wantlist=1`, `wantlist='yes'` and even the truthy string `wantlist='False'` comma-joined / failed loops where real keeps the list (Python truthiness of the templated value).
**Repro origin.** `/tmp/audit-lookups/wantlist-truthy`, `/tmp/audit-lookups/wantlist-loop-yes`, `/tmp/audit-lookups/wantlist-handrolled`, `/tmp/audit-lookups/when-wantlist`.

`expected.out` was captured with `bin/krikri-capture-case` from real ansible-core 2.21.6.
