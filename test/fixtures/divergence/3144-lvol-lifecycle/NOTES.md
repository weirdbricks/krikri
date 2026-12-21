# #3144 - community.general.lvol full byte-to-byte comparison (create, absent, thin pool/volume, snapshot, activation and check-mode shapes)

- Issue: https://github.com/weirdbricks/krikri/issues/3144
- Class: behavioural parity audit against ansible-core 2.21.6 +
  community.general 12.5.0.

The case pins community.general 12.5.0's `lvol.py` through a case-local
`envcoll/` tree (`ANSIBLE_COLLECTIONS_PATH=envcoll` in `env.txt`). The fake
`lvm`/`vgs`/`lvs`/`lvcreate`/`lvremove`/`lvchange`/`lvextend`/`lvreduce`
scripts under `fakebin/` make every invocation and its C locale environment
deterministic without touching host LVM state; each task dumps its registered
result with `to_json` and the per-scenario `argv.log`, so result fields, key
order, argv ordering, check-mode `--test` placement and failure shapes compare
byte for byte.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 (see the corpus README).
