# #3618 - lookup('file'/'template') loses imported playbook's search path

- Issue: https://github.com/weirdbricks/krikri/issues/3618
- Class: tier 1 behaviour (wrong result/error)

**What diverged.** `lookup('file', 'data.txt')` and `lookup('template', 't.j2')` in a play imported from `playbooks/site.yml` did not search the imported playbook's directory via `ansible_search_path`, so the hand-rolled path missed the files and the engine path only checked `role_path`.
**Repro origin.** `/tmp/audit-lookups/file-subdir-filter`.

`expected.out` was captured with `bin/krikri-capture-case` from real ansible-core 2.21.6.
