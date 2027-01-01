# 3919 - wide-int param skipped copy's non-string crash check

- Issue: https://github.com/weirdbricks/krikri/issues/3919
- Class: non-string literal param type detection for bigint sentinels

## What diverged

A YAML integer wider than Int64 travels through krikri as a
`BIGINT_SENTINEL_PREFIX`-marked string. Real ansible parses it as a Python
int, so `copy: dest: 99999999999999999999999999` is a non-string literal and
the action plugin crashes on `.endswith`:

    Task failed: '_AnsibleTaggedInt' object has no attribute 'endswith'

krikri treated the sentinel string as a plain str in
`non_string_native_scalar`, so the crash checks never fired and the task ran.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
