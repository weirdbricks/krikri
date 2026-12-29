# #3630 - consecutive invalid UTF-8 bytes display collapsed per run

- Issue: https://github.com/weirdbricks/krikri/issues/3630
- Class: tier 1 behaviour (wrong display text)

**What diverged.** A consecutive run of invalid UTF-8 bytes (decoded as a
run of surrogateescape characters) was displayed as one `?` per byte
(`abc?? def`) instead of real's one `?` for the whole CPython encode-error
run (`abc? def`).

**Repro origin.** `/tmp/audit-lookups/invalid-utf8-routes`, `/tmp/audit-lookups/file-invalid-utf8`.

`expected.out` was captured with `bin/krikri-capture-case` from real ansible-core 2.21.6.
