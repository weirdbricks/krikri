# #2644 - stat: symlink result key order and the all-None `selinux_context`

- Issue: https://github.com/weirdbricks/krikri/issues/2644
- Playbook: `000025-multi-stat-chaos.yml` / `000021-multi-stat-happy.yml` /
  `000053-stat-chaos.yml` - krikri-playbook-generator rows credited to `stat`
- Class: output gap (stat result key order, `selinux_context` shape)

**The stats rows that filed this were all misattributed.** `kpg_playbook.module`
is the playbook's lead module, and `triage_group` files the same signatures
under the module whose task actually differed:

- `kpg___1795959409` / `000025-multi-stat-chaos.yml` (output,
  `d2e9c0bcd48e`) is `kpg:user` #2047 - the diff is `User #25.1`; the
  `Stat #25.0` task is `ok:` on both engines.
- `kpg___1795594564` / `000021-multi-stat-happy.yml` (state,
  `state:9399966de7af`) is #1802, closed 2026-11-25: the only differing
  state line was the `Subversion #21.1` task's `.svn/wc.db` sha256 (each
  reference image seeds its own svn repo, so the two images can never
  agree; real ansible disagrees with itself across them) and the generator
  masks it (`ByteDiff::MASKS`).
- `kpg___1793888126` / `000053-stat-chaos.yml` (`a1b669c41a37`) is #898,
  closed 2026-11-05: the diff was the `Unsupported parameters ...` list
  naming `get_selinux_context`, which the pinned ansible-core 2.21.6 does
  list today - the generated task now prints identically.

Replaying all three playbooks through the generator's podman backend on
current `main` (check + real, 6 comparisons) reports **0 divergent**, and a
fresh stat round (`--modules stat --count 36 --chaos-percentage 25 --seed
1795594564 --tasks-per-playbook 2`, 80 comparisons) reports no divergence in
any `Stat #N` task - its 14 divergent comparisons are all the generator's
`ansible_delegated_vars` probe (issue #2660). The one stat value that does
differ inside that dump is gap 2 below: `000028-stat-happy` drew
`get_selinux_context: true` by chance, and real's `[null, null, null]`
appeared on krikri's side with a fourth null.

Reviewing `plugins/stat.cr` against
`ansible-core` 2.21.6's `ansible/modules/stat.py` and
`AnsibleModule#selinux_context`/`selinux_initial_context` found two real,
still-present gaps (both reproduced with `ansible-playbook` 2.21.6 and
krikri on the same host, `-i localhost, -c local`):

1. **Symlink result key order.** `stat.py` adds `lnk_source`, then
   `lnk_target`, right after the `readable`/`writeable`/`executable`
   booleans and looks `pw_name`/`gr_name` up only after that. krikri put
   `pw_name`/`gr_name` first and appended `lnk_target` then `lnk_source`,
   so a registered result renders `... "gr_name": "x", "lnk_target": ...,
   "lnk_source": ...` where real prints `... "lnk_source": ...,
   "lnk_target": ..., "pw_name": ...` - visible in `r.stat | to_json` and
   `r.stat.keys()` (the `-v`/debug dump sorts, so only a raw dict render
   shows it).
2. **`selinux_context` length on a non-MLS host.**
   `AnsibleModule#selinux_initial_context` is `[None, None, None]` and only
   appends the `selevel` placeholder when `selinux_mls_enabled()` is true,
   so a non-SELinux (or non-MLS) host answers **three** nulls. krikri
   hardcoded four, printing `[null, null, null, null]`.

`playbook.yml` pins the round's own `Stat #25.0` task shape (its `ok:` line
is identical on both engines, as in the row) plus the two shapes above. The
fixtures are seeded by the playbook itself (`check_mode: false`, explicit
modes), not from a checked-in umask-derived file. Only key lists and the
`selinux_context` value are dumped - never the whole stat dict - because
`atime`/`inode` move between runs.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`. The dump pins the **non-SELinux / non-MLS**
answer (this box, the CI container and the podman reference images); on an
SELinux+MLS host both engines answer the live 4-part context instead, so a
replay there would need a recapture.

Not pinned here (found in the same review, left alone): a failed `stat` task
(often a path whose parent is a file, `ENOTDIR`, or a `follow: true` symlink
loop, `ELOOP`) registers `exception: "[Errno 20] Not a directory: b'<path>'"`
where real 2.21 registers `exception: "(traceback unavailable)"` - its
`AnsibleModule` error summary is transformed to that placeholder on the way
into a registered result when traceback display is off. The `[ERROR]` header
line above the failure is identical on both engines (both print the errno
text), so this is the engine's exception-result model, not this module: every
core plugin whose `fail_json` passes an exception object carries it.
