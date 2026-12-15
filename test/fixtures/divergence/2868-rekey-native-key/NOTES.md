# #2868 - rekey_on_member keeps native key types

- Issue: https://github.com/weirdbricks/krikri/issues/2868

Real's `rekey_on_member` builds a Python dict, so a non-string member value
keeps its native key type: `[{'id':1}]` rekeys to key int `1`, and a
`['1']` lookup misses. krikri stringified every key, so `.keys() | list`
reported `["1", "2"]` and `['1']` found the item. The fix encodes non-string
keys with the engine's marked-key encoding, which its key decode/format paths
undo.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`; krikri output is never used as the recording.
