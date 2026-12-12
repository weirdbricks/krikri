# #2591 - mount_facts module-level failures for sources / mount_binary

- Issue: https://github.com/weirdbricks/krikri/issues/2591
- Class: ansible.builtin.mount_facts (core module), fail_json results

**Verified against real ansible-playbook 2.21.6** (capture tool above),
which is what `expected.out` was recorded from.

Real's collection pass fails the module (a plain `fail_json`, so an
`[ERROR] Task failed: Module failed: ...` block plus a `fatal:` line) where
krikri used to return `mount_points: {}` as if nothing was mounted:

1. `sources: ['']` — `get_sources()` rejects an empty entry with
   `sources contains an empty string` before reading anything. krikri's
   list parser dropped empty members, so the request fell back to the
   default `all`.
2. `mount_binary` that `get_bin_path(required=True)` cannot resolve —
   `Failed to find required executable "<name>" in paths: <PATH>`. The
   search list is PATH plus `/sbin`, `/usr/sbin`, `/usr/local/sbin` when
   absent, and the corpus harness pins PATH
   (`DivergenceCase::CASE_PATH`) so the message is reproducible.
3. A `mount_binary` that runs but exits non-zero —
   `Failed to execute <resolved>: Command '<resolved>' returned non-zero
   exit status <rc>.` (CalledProcessError's own wording). `/bin/false`
   keeps this host-independent.

Note the exact-device filter case in the sibling
`2591-mount-facts-fstab-entry-shape` case covers the non-failure half.
