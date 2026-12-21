# 3142 - ansible.builtin.group command and result-shape audit

- Issue: https://github.com/weirdbricks/krikri/issues/3142
- Class: group command construction/result shapes vs ansible-core 2.21.6

Every mutating binary is a stub on the task's PATH, so the host group
database is untouched while the full argv (gid/gid_min/gid_max normalized
as Python ints, bool ints kept as str(True), order of -g/-o/-r/-K),
success stdout/stderr result keys and key order, absent-path post-check
system/gid, and fail_json(name, msg=stderr) shape are pinned. `expected.out`
is `bin/krikri-capture-case` on ansible-core 2.21.6.
