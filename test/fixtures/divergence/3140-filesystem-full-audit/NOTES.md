# #3140 - community.general.filesystem full byte-to-byte audit

- Issue: https://github.com/weirdbricks/krikri/issues/3140
- Parity target: ansible-core 2.21.6 + community.general 12.5.0

## What diverged

Audited the native plugin against filesystem.py's full fstype class
table, argument validation, result shapes, idempotency, `force`,
`opts`, `uuid`, `resizefs`, check mode and failure shapes:

1. `resizefs` was unimplemented. Real grows ext2/3/4, xfs, btrfs, f2fs,
   vfat, lvm, bcachefs and ufs filesystems (resize2fs, xfs_growfs,
   btrfs filesystem resize max, resize.f2fs, fatresize, pvresize,
   bcachefs device resize, growfs), reports the class-name whole-device
   and check-mode messages, requires a mountpoint for xfs/btrfs, and
   fails other fstypes with "module does not support resizing <fstype>
   filesystem yet.". A per-fstype output parser failure warns
   `unable to process <info> output '<repr>'` and fails
   `unable to process <info> output for <dev>`.
2. The Btrfs/F2fs class constructors were not mirrored: real runs
   `mkfs.btrfs --version` (choosing `-f` only for >= 3.12, warning when
   unidentifiable) and `mkfs.f2fs /dev/null` (choosing `-f` only for
   >= 1.9.0) before idempotency, even in check mode. Krikri hardcoded
   the force flag and skipped the probes.
3. `blkid` was invoked without `get_bin_path(required=True)`; a missing
   blkid now fails with Ansible's searched-paths wording before any
   mkfs/wipefs attempt.
4. `dev:` is `type: path`: `~` and `$VAR` expansion was missing before
   the existence check and every command.
5. `uuid:` support and shapes: `uuid:` unsupported check now runs after
   the class constructor's probe (matching real's failure precedence);
   lvm's create argv carries `--norestorefile` after `-u --uuid`; xfs
   create runs `xfs_admin -U` as a second command (real's
   `CHANGE_UUID` path); same-fs uuid uses tune2fs/xfs_admin/pvchange with
   the class-specific argv (`pvchange -u` has no value argument); the
   upstream check-mode spelling `change: true` (not `changed`) and its
   empty `msg` on a real reset are reproduced; opts already containing
   the uuid flag are not doubled.
6. run_command(check_rc=True) failure key order for the registered
   2.21.6 result is `changed, failed, exception, msg, rc, cmd, stdout,
   stderr, stdout_lines, stderr_lines` (the plugin's wire order now
   matches the module's fail_json insertion order).
7. Plugin-side argument validation now matches AnsibleModule: aliases
   and their warnings in spec order, mutually exclusive `resizefs|uuid`
   before missing `dev`, bool types in spec order, choices, required_if,
   unsupported parameters last, and explicit-null wording.

## Fixture

`fakebin` stubs every tool the module resolves through PATH (blkid,
mkfs.*/mkswap/pvcreate/newfs, wipefs, tune2fs/resize2fs, xfs_*/findmnt,
btrfs/dump.f2fs/resize.f2fs/fatresize, pvs/pvresize/pvchange, bcachefs,
dumpfs/growfs). State is tracked in `<image>.blkidtype` files inside
this case's scratch tree, never on a real block device, and `calls.log`
pins the resolved argv of every probe/mutation. The playbook covers
create/opts/uuid/force/idempotency/absent/check mode, all resizefs
branches and failures, btrfs/f2fs version probes, path expansion,
validation errors and alias warnings. `expected.out` is a real
ansible-core 2.21.6 capture via `bin/krikri-capture-case`.
