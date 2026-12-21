# #3139 - community.general.easy_install full byte-to-byte comparison (argument and result shapes)

- Issue: https://github.com/weirdbricks/krikri/issues/3139
- Class: behavioural parity audit against ansible-core 2.21.6 +
  community.general 12.5.0.

The case pins community.general 12.5.0's `easy_install.py` through a
case-local `envcoll/` tree (`ANSIBLE_COLLECTIONS_PATH=envcoll` in
`env.txt`). The fake `easy_install`/`virtualenv` scripts under `fakebin/`
make resolution, probe/install argv, virtualenv creation, check mode and
failure shapes deterministic without touching host state; every task's
registered result is dumped with `to_json` so result fields and key order
compare byte for byte.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 (see the corpus README).
