# 3112 - a failed `state: mounted` must surface mount(8)'s fstab-driven error text

- Issue: https://github.com/weirdbricks/krikri/issues/3112
- Class: tier-1 behavioural (task result `msg` text) + host state

**What diverged.** The kpg mount batch (seed 3112) generated `state: mounted`
tasks whose fstab entry carried a non-numeric `dump` field (e.g. `dump:
znfkgk` - the option is `type: str`). Real's failure read
`Error mounting <path>: mount: /etc/fstab: parse error at line 4 -- ignored\nmount: <path>: can't find in /etc/fstab.\n`
while krikri's read
`Error mounting <path>: mount: <path>: unknown filesystem type 'dangvc'.\n       dmesg(1) may have more information after failed mount system call.\n`
Two other rows of the same batch were flagged as host-state divergent: with
`backup: true` real left a SECOND timestamped fstab backup (the one its
failed-mount undo takes) and krikri left one.

**Why.** Two separate omissions in plugins/mount.cr's `state: mounted`
path, both against ansible.posix.mount's mount.py:

1. real's `mount()` mounts BY THE FSTAB ENTRY IT JUST WROTE -
   `mount [-T <fstab>] <name>` (`_set_fstab_args` adds the `-T` only for a
   non-default fstab), with the entry supplying src/fstype/opts - so a
   broken entry surfaces as mount(8)'s own fstab text ("parse error ...
   -- ignored", "can't find in ..."). krikri ran
   `mount -t <fstype> -o <opts> <src> <path>`, bypassing the fstab
   entirely and printing the direct-argument failure instead. Fixed by
   issuing the same fstab-driven command (the `remount_after_fstab_change`
   fallback already used it).
2. real's failed-mount undo calls `write_fstab` again to restore the
   pre-edit lines, and `write_fstab` backs the just-written fstab up
   whenever `backup: true` (its `module.backup_local`) - two backup files
   survive, the second holding the post-edit content. krikri's restore
   wrote the old lines without that second backup. Fixed by mirroring it.

Real also rmdirs the mountpoint components it created (deepest first) on
failure; krikri tracked only the leaf. Now tracked component-wise like
mount.py's `dirs_created`.

**Fixture.** The kpg row's shape reduced to one task (garbage `dump` field
so the fstab-driven error is deterministic at any privilege level - a
VALID entry makes mount(8) stop at "must be superuser to use mount." for a
non-root runner before the device lookup), plus a `cat <fstab>` probe that
pins the restore. `expected.out` is `bin/krikri-capture-case`'s capture
from real ansible-core 2.21.6.

`env.txt` sets `ANSIBLE_DEPRECATION_WARNINGS=0`: the mount payload's
`ansible.module_utils._text` import deprecations are warning-tier output
whose emission differs per capture environment (real's local runs print
them on some hosts and not others; the in-process replay environment has
no `_text` shim warnings at all while krikri's baked table reproduces
them), and this case pins the mount command shape and rollback, not
warning text. Both engines honor the setting, so the compared transcript
is deterministic.
