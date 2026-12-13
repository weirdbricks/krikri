# zfs: unavailable-module skip where real runs the module

- issue: #2531 (https://github.com/weirdbricks/krikri/issues/2531)
- divergence: every `community.general.zfs:` task took the
  unavailable-module skip (`skipping:`, recap `skipped=1`, exit 4 with an
  "uses unimplemented plugin" line) where real executes the module and
  fails the task - at argument validation, or at the
  `get_bin_path("zfs", required=True)` probe on a host without ZFS utils.

The case covers only the surface reachable without a ZFS kernel module:
required-args and choices validation, the dict conversion of
`extra_zfs_properties`, the unsupported-parameters check, main()'s
origin-on-snapshot refusal (which real runs before the binary lookup),
and the binary lookup itself. `expected.out` is a real ansible-core
2.21.6 capture (`bin/krikri-capture-case`); the get_bin_path message
names the searched PATH, which the capture tool pins to the standard
system directories so the recording is machine-independent.
