# #3808 - rekey_on_member accepts member= and ignores key=

- Issue: https://github.com/weirdbricks/krikri/issues/3808

**What diverged.** ansible-core's filter is
`rekey_on_member(data, key, duplicates='error')`: the keyword is `key`, and
CPython refuses any other keyword before the filter body runs. krikri read the
keyword `member` instead, so `rekey_on_member(key='id')` searched for the empty
key `""` and failed with `Key '' was not found.`, while the bogus
`rekey_on_member(member='id')` was silently accepted. krikri now reads `key=`
and refuses an unknown keyword with
`rekey_on_member() got an unexpected keyword argument 'member'`, the way
CPython does.

The missing-`key`-argument case (`rekey_on_member()` with no key at all) is a
separate divergence, tracked in #3809.

`expected.out` is real ansible-core 2.21.6.