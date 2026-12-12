# #2672 - a refused chown/chgrp must fail the replace task

- Issue: https://github.com/weirdbricks/krikri/issues/2672
- Module: `ansible.builtin.replace`
- Class: behaviour + output gap (krikri reported success where real fails)

## What diverged

`owner:`/`group:` go through basic.py's `set_owner_if_different` /
`set_group_if_different`, which answer a refused chown with
`fail_json(msg='chown failed', exception=ex)` and a refused chgrp with
`fail_json(msg='chgrp failed')` - the play stops there and the result
carries the path's stat block. krikri ran mode: first, swallowed the
chown/chgrp refusal, reported `changed: true` and ran on; the
`attributes:`/`seuser:`/`setype:` params were accepted and never
applied at all.

```
 real/krikri now:
 [ERROR]: Task failed: Module failed: chown failed: [Errno 1] Operation not permitted: b'/proc/version'
 fatal: [localhost]: FAILED! => {"changed": false, "gid": 0, "group": "root", "mode": "0444", "msg": "chown failed", "owner": "root", "path": "/proc/version", "size": 0, "state": "file", "uid": 0}
```

The same fix moves the attribute setters into basic.py's order
(SELinux context, owner, group, mode, attributes), so a task whose
`owner:` is refused leaves the `mode:` untouched exactly like real,
and a task whose `group:` name cannot be resolved has already had its
`owner:` applied. This is the lineinfile #2652 fix landed for replace.

## Fixture

`/proc/version` is the target: procfs refuses chown for every caller,
and its stat block is identical on every host (uid 0, gid 0, mode
0444, size 0), so the recording does not depend on the recording
user's own name or ids - the same target issue #2343's chgrp case and
#2652's lineinfile case use. A regexp that matches nothing leaves the
content alone, so the only things that happen are the refused
chown/chgrp. The plugin-level failure shapes (lookup failures,
invalid mode, chattr, SELinux no-op) are pinned in-process by
`test/integration/replace_test.cr` (#2672 cases there).

The replay skips when the suite itself runs as root: a privileged
chown of a procfs file is not refused on every kernel, and this case
must never mutate the machine to find out.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
