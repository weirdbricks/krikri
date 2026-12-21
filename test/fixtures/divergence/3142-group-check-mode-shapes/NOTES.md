# 3142 - ansible.builtin.group check-mode and validation audit

- Issue: https://github.com/weirdbricks/krikri/issues/3142
- Class: group argument validation/result shapes vs ansible-core 2.21.6

Runs entirely under `--check` against existing/minimal host groups (no
mutation). Pins gid int normalization, explicit-null gid handling,
required_if key-presence semantics for `non_unique`, local gid-conflict
ordering before check-mode exit, and the validation failure shapes.
`expected.out` is `bin/krikri-capture-case` on ansible-core 2.21.6.
