# #3753 - get_url rejects arbitrary shake_* checksum names as unknown

- Issue: https://github.com/weirdbricks/krikri/issues/3753
- Class: `get_url` checksum verification; found by an audit sweep of
  `src/krikri/base_plugin.cr`.

**What diverged.** `BasePlugin#native_checksum` sent every name starting
with `shake_` to the exact-names SHAKE hexdigest crash, so `shake_foo`
reported `hexdigest() missing required argument 'length' (pos 1)`. Real
ansible only has `shake_128`/`shake_256` in `AVAILABLE_HASH_ALGORITHMS`,
so any other `shake_*` name fails the ordinary lookup with `Could not
hash file ... Available algorithms: ...`.

**Fix.** `native_checksum` now treats only the exact `shake_128` and
`shake_256` names as the SHAKE crash; every other name goes through the
exact-name unknown-algorithm failure.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
