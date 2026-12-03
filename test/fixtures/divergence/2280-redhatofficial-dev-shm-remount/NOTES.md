# RedHatOfficial.rhel9_cis_server_l1: state: mounted never remounts a changed mount point

- issue: https://github.com/weirdbricks/krikri/issues/2280
- role: RedHatOfficial.rhel9_cis_server_l1 (rocky)
- round dirs: /home/labros/git_work/krikri-role-tester/logs___1796309665/RedHatOfficial_rhel9_cis_server_l1,
  /home/labros/git_work/krikri-role-tester/logs___1796310661/RedHatOfficial_rhel9_cis_server_l1
- phase: cold and warm
- task: 'Add noexec Option to /dev/shm: Ensure /dev/shm is mounted with noexec option'
- divergence: krikri writes the fstab entry and reports changed, but never
  remounts, so the running mount keeps its old options

## What diverged

The role adds the `noexec` option to `/dev/shm` by writing `opts:` through
`ansible.posix.mount` with `state: mounted`. On a `/dev/shm` that is already
mounted, ansible's `state: mounted` branch is:

```python
name, backup_lines, changed = _set_mount_save_old(module, args)   # writes fstab
if ismount(name) or is_bind_mounted(...):
    if changed and not module.check_mode:
        res, msg = remount(module, args)     # bare `mount -o remount [-T fstab] path`
        changed = True
```

so the fstab edit is followed by a remount that re-reads the entry just
written, and `/dev/shm` ends up with

```
rw,nosuid,nodev,noexec,seclabel,inode64
```

krikri's `ensure_mounted` returned as soon as `currently_mounted?` was true,
so the fstab was rewritten and `changed: true` reported while the live mount
kept `rw,nosuid,nodev,seclabel,inode64`. The role's very next task,
"Add nosuid Option to /dev/shm: Create mount_info dictionary variable", runs
`findmnt /dev/shm` and prints those options, so the round's transcripts parted
there in the cold phase and, because krikri's cold run leaked the stale
option set, the warm phase then showed `ok` where ansible showed `skipping`
for "Make sure noexec option is part of the to /dev/shm options" and
`changed` where ansible showed `ok` for the mount itself.

## Corpus fit

`expected.out` is real ansible-core 2.21.6's transcript for the role's task,
captured with `bin/krikri-capture-case`. Two adaptations, both because a
recording has to be replayable and safe on any host:

- `path:` is `/` rather than `/dev/shm`. The divergence is entirely in the
  already-mounted branch of the module, which `/` reaches the same way, while
  the recording host cannot remount *or* unmount `/` - so the transcript is
  the remount attempt failing (and ansible's `umount` + `mount` fallback
  failing too). That is exactly the observable difference: krikri used to
  report `changed: true` here without running either command. Using
  `/dev/shm` instead would unmount it on a privileged run.
- `fstab:` points at the case's own empty `fstab` file, so the module has an
  entry to write instead of touching the host's `/etc/fstab`. The role's own
  `when:` block is dropped, as in the other cases extracted from this role.

`env.txt` turns deprecation warnings off for both engines: the module's
import deprecations are unrelated warning-tier noise, and krikri also emits
ansible.posix's `warnings`-to-`exit_json` deprecation for the release line it
resolves, which would otherwise fail the transcript on a line this case is not
about.

## The rest of the same round's diff

The round's diff also carried `/root` and `/tmp` `nlink`/`size` differences
(ansible leaves its `~/.ansible/tmp` scratch dirs behind, krikri deliberately
creates none on the target) and cold-phase `/efi` and `systemd-journal-remote`
results that both engines report identically in the warm phase - host state,
not a playbook-visible engine difference. The first divergence in the cold
transcripts was this mount one.
