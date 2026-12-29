# #3618 - first_found ignored files=/paths= kwargs and returned relative paths

- Issue: https://github.com/weirdbricks/krikri/issues/3618
- Class: tier 1 behaviour (wrong result/error)

**What diverged.** `lookup('first_found', files=[...])` and `lookup('first_found', 'x', paths=[...])` were not supported in either arm (terms were empty or paths ignored), and the hand-rolled arm returned a relative `./data.txt` instead of real's absolute normalized path.
**Repro origin.** `/tmp/audit-lookups/ff-kwargs`, `/tmp/audit-lookups/ff-paths-kwarg`, `/tmp/audit-lookups/ff-skip-files-kwarg`, `/tmp/audit-lookups/ff-relative-output`.

`expected.out` was captured with `bin/krikri-capture-case` from real ansible-core 2.21.6.
