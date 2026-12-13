# #2618 - a failing vgs is real lvg's task failure, not "the VG does not exist"

- Issue: https://github.com/weirdbricks/krikri/issues/2618
- Class: output gap (command failures / module preconditions)

**What diverged.** real lvg.py's `find_vg()` runs
`vgs --noheadings -o vg_name,pv_count,lv_count --separator ';'` through
`module.run_command(..., check_rc=True)` before anything else, so a vgs
that cannot read the LVM metadata fails the task with basic.py's
check_rc result - `cmd`, `rc`, `stdout`, `stderr`, their `*_lines`, and
`msg` = the rstripped stderr - whatever the requested state is. krikri
appended the VG name to that argv, swallowed stderr, and read any
non-zero rc as "the VG does not exist": a `present` call then walked on
into the existence check/`vgcreate` path (reporting e.g. `Device ... not
found.` or a spurious create), and `state: absent` reported an unchanged
`ok` on a host where real fails. Verified engine to engine with fake vgs
shims on PATH, in real and `--check` mode.

**Fix.** The discovery command is now exactly real's (no vg argument,
real filters the rows in Python), run through
`get_bin_path("vgs", required=True)`, and a non-zero rc is
`run_command(check_rc=True)`'s failure result built by the shared
`RunCommandFailure.nonzero_exit`.

**Fixture.** Two localhost tasks (present and absent) against a fake
`vgs` that exits 5 with a metadata-read error; both engines print the
same run_command failure result. `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6 plus
community.general 12.5.0 - the release krikri's baked collection pins
target. The capture tool's scratch `HOME` hides `~/.ansible/collections`
and would otherwise fall back to the collections bundled with the
`ansible` package (13.5.1, whose lvg is the CmdRunner rewrite), so the
capture ran with `ANSIBLE_SITE_PACKAGES` pointed at a directory placing
the same 2.21.6 `ansible/` package next to the pinned 12.5.0
`ansible_collections/` tree (the 2170-kpg-zypper case's convention).
