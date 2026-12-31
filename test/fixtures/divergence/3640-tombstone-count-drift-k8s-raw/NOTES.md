# #3640 - module_registry: tombstone comment says 159 entries, block holds 160

- Issue: https://github.com/weirdbricks/krikri/issues/3640
- Class: code quality / comment drift (no behavioral divergence)

**What diverged.** The collection-tombstone block comment claimed 159 entries
while the block holds 160; `kubernetes.core.k8s_raw` (issue #2112) was added
after the count was written. The fix corrected the comment to 160 and added a
spec that guards the count against the block's actual key count.

**Fixture.** A minimal localhost play running the tombstoned
`kubernetes.core.k8s_raw` module, with the pinned kubernetes.core 6.1.0
`MANIFEST.json` + `meta/runtime.yml` in `envcoll/` so real ansible reaches the
load-time refusal. `expected.out` was captured with `bin/krikri-capture-case`.
