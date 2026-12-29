# #3618 - lookup('file') loses an include_tasks file's directory

- Issue: https://github.com/weirdbricks/krikri/issues/3618
- Class: tier 1 behaviour (wrong result/error)

**What diverged.** `lookup('file', 'data.txt')` inside `sub/tasks.yml` included from the playbook did not resolve through `ansible_search_path` (which carries the included task file's directory first), so neither evaluation arm found `sub/data.txt`.
**Repro origin.** `/tmp/audit-lookups/file-include-subdir`.

`expected.out` was captured with `bin/krikri-capture-case` from real ansible-core 2.21.6.
