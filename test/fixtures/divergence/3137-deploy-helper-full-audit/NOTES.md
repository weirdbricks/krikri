# #3137 - community.general.deploy_helper full byte-to-byte comparison

- Issue: https://github.com/weirdbricks/krikri/issues/3137
- Class: behavioural parity audit against ansible-core 2.21.6 +
  community.general 12.5.0.

The case pins community.general 12.5.0's `deploy_helper.py` through a
case-local `envcoll/` tree (`ANSIBLE_COLLECTIONS_PATH=envcoll` in
`env.txt`) and exercises the defaults-vs-explicit-empty/null rules,
`release: null`/`""` finalize crash, cleanup `os.listdir` crashes,
negative/boolean `keep_releases` slice semantics, dangling `current`
symlink facts, path/attributes alias warnings, check-mode mode/attribute
detection, and the `state: absent` empty-list fact. Every task writes only
inside the scratch tree; `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6.
