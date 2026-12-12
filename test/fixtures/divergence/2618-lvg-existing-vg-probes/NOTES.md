# #2618 - lvg's existing-VG probes: no-pvs no-op, vgchange, pvresize, UUID resets

- Issue: https://github.com/weirdbricks/krikri/issues/2618
- Class: output gap (missing branches / destructive default)

**What diverged.** On an existing VG, krikri only implemented the PV
diff. real lvg.py (community.general 12.5.0) additionally runs:

- nothing at all when `pvs` is omitted: its PV diff AND the
  pvresize/reset_pv_uuid walk sit inside `if dev_list:`. krikri treated
  the absent `pvs` as an empty request and ran `vgreduce --force` for
  every PV the VG had. Live-verified: real `ok` unchanged, krikri
  `changed` after reducing the VG's only PV.
- `state: active`/`inactive` through `vgchange`: `vgchange --help`
  decides whether `--setautoactivation` exists, `vgs -o
  lv_attr[,autoactivation] --separator ';' <vg>` reports the LV states,
  and the module then runs `vgchange --setautoactivation y|n <vg>` and
  `vgchange --activate y|n <vg>` as needed. krikri treated both states
  as `present` and never touched vgchange (and its stray vgreduce
  usually made the task report `changed` for the wrong reason).
- `reset_vg_uuid` (`vgchange -u <vg>`), `pvresize` (`pvdisplay` ->
  `pvresize <dev>` -> `pvdisplay`, with "Failed executing pvresize
  command." carrying the command's rc/err/out when the PV size did not
  grow) and `reset_pv_uuid` (`pvs -o uuid` -> `pvchange -u` -> `pvs -o
  uuid`, with "PV (<dev>) UUID change failed" carrying pvchange's
  rc/err/out). krikri accepted all three options and silently ignored
  them, reporting `ok` where real reported `changed` (real mode) or
  `changed` where real did too but with the commands missing from the
  host.

**Fix.** Those branches are implemented with real's argv, ordering
(vgchange autoactivation before --activate; per-device pvresize before
reset_pv_uuid; adds before removes) and check_mode semantics (the
probes still run, mutations do not; reset_pv_uuid still reads the
original UUID first).

**Fixture.** Five localhost tasks against one canned fake LVM tool set:
no-pvs no-op, `state: active` (autoactivation supported and disabled
-> changed), `reset_vg_uuid` (changed), `pvresize` + `reset_pv_uuid` on
the VG's current PV (pvdisplay grows the PV between the two reads, the
UUID changes -> changed), and `state: inactive` when the LVs are
already inactive (unchanged). `expected.out` was captured with
`bin/krikri-capture-case` from ansible-core 2.21.6 + community.general
12.5.0 (see `2618-lvg-vgs-check-rc/NOTES.md` for the
`ANSIBLE_SITE_PACKAGES` pin).

**Limit.** `devs_to_add`/`devs_to_remove` are Python sets in real, so
multiple adds/removes come out in hash order - two real runs can pick
different orders. The fixture uses one of each; the plugin keeps the
requested order.
