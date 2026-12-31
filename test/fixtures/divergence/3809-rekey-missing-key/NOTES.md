# 3809 - rekey_on_member defaults missing key argument instead of raising

- Issue: https://github.com/weirdbricks/krikri/issues/3809

**What diverged.** When the required key argument was omitted, krikri
defaulted it to `""` and failed with `Key '' was not found.`. Real
ansible-core's `rekey_on_member(data, key, duplicates='error')` fails at
Python argument binding with `rekey_on_member() missing 1 required
positional argument: 'key'`, with no offending-item cause record.

`expected.out` is real ansible-core 2.21.6.
