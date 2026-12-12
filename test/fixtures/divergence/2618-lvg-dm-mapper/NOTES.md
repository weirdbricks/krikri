# #2618 - lvg maps a /dev/dm-N PV name through dmsetup

- Issue: https://github.com/weirdbricks/krikri/issues/2618
- Class: output gap (device naming)

**What diverged.** real lvg.py's `parse_pvs()` replaces every pvs row
whose name starts with `/dev/dm-` with `/dev/mapper/<name>` (the `name`
column of `dmsetup info -C --noheadings -o name <dm_device>`) before
any comparison or command: the PV diff, the pvresize/reset_pv_uuid walk
and the `vgreduce`/`vgextend` argv all use the mapper path. krikri kept
the raw dm name, so it diffed and reduced a device LVM does not know.
Live-verified with a fake vgreduce that rejects `/dev/dm-0` (as real LVM
does: `Physical volume "/dev/dm-0" not found`) but accepts
`/dev/mapper/...`: real reported `changed`, krikri failed with
`Unable to reduce vg1 by /dev/dm-0.` and the fake's rc/stderr. A
failing (or missing) dmsetup fails real's task with "Failed executing
dmsetup command." carrying dmsetup's rc/err; krikri's code now does the
same.

**Fixture.** One task on an existing VG whose only PV is `/dev/dm-0`,
requesting a different device so the diff has one add and one remove.
`expected.out` was captured with `bin/krikri-capture-case` from
ansible-core 2.21.6 + community.general 12.5.0 (see
`2618-lvg-vgs-check-rc/NOTES.md` for the `ANSIBLE_SITE_PACKAGES` pin).
