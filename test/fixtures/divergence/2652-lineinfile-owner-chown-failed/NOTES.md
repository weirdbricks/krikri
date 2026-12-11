# #2652 - a refused chown must fail the lineinfile task

- Issue: https://github.com/weirdbricks/krikri/issues/2652
- Module: `ansible.builtin.lineinfile`
- Class: behaviour + output gap (krikri reported success where real fails)

## What diverged

`owner:` goes through basic.py's `set_owner_if_different`, which answers a
refused chown with `fail_json(msg='chown failed', exception=ex)` - the play
stops there and the result carries the path's stat block. krikri `rescue
nil`-ed the chown, reported `changed: true` and ran on through every later
task, so a non-privileged run silently never applied an ownership real Ansible
refuses to fake.

```
 real/krikri now:
 [ERROR]: Task failed: Module failed: chown failed: [Errno 1] Operation not permitted: b'/proc/version'
 fatal: [localhost]: FAILED! => {"changed": false, "gid": 0, "group": "root", "mode": "0444", "msg": "chown failed", "owner": "root", "path": "/proc/version", "size": 0, "state": "file", "uid": 0}
```

The same fix moves the attribute setters into basic.py's order (owner, group,
mode - it used to chmod first), so a task whose `owner:` is refused leaves the
mode untouched exactly like real.

## Fixture

`/proc/version` is the target: procfs refuses chown for every caller, and its
stat block is identical on every host (uid 0, gid 0, mode 0444, size 0), so
the recording does not depend on the recording user's own name or ids - the
same target issue #2343's chgrp case uses. `state: absent` with a regexp that
matches nothing leaves the content alone, so the only thing that happens is
the refused chown.

The round's own lineinfile row was the `meta: noop` warning of issue #1003
(fixed in 0.9.2524) and replays byte-identically on current main; this shape
comes from issue #2652's parity review, A/B'd against real ansible-core 2.21.6
on an unprivileged run.

The replay skips when the suite itself runs as root: a privileged chown of a
procfs file is not refused on every kernel, and this case must never mutate
the machine to find out.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
