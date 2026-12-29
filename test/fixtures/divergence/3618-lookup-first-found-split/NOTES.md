# #3618 - first_found did not split comma/semicolon strings nor warn

- Issue: https://github.com/weirdbricks/krikri/issues/3618
- Class: tier 1 behaviour (wrong result/missing deprecation)

**What diverged.** A first_found term or option string containing `,;' (files) or `,:;' (paths) was not split into candidates and did not emit real's `Automatic splitting of ... on ... is deprecated.` warning with `Provide a list of paths for ... instead.`, in either arm. The hand-rolled arm also returned relative paths.
**Repro origin.** `/tmp/audit-lookups/ff-split`, `/tmp/audit-lookups/ff-routes`, `/tmp/audit-lookups/ff-query-type`, `/tmp/audit-duplication/ff-q-comma`, `/tmp/audit-duplication/first-found-comma`.

`expected.out` was captured with `bin/krikri-capture-case` from real ansible-core 2.21.6.
