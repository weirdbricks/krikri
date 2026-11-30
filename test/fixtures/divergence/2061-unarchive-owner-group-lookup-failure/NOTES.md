# #2061 - unarchive: an unresolvable owner:/group: name reports chgrp's own error

- Issue: https://github.com/weirdbricks/krikri/issues/2061
- Playbook: `krikri-playbook-generator` case `000015-multi-sysvinit-chaos` (kpg)
- Class: behavioural gap (failure message, result shape and `changed`)

**What diverged.** The generated playbook's `Unarchive #15.1` task passes
`group: '{{ ''{{ kpg_group }}'' }}'`, which renders once to the literal
`{{ kpg_group }}`. No host has a group by that name, so both engines failed
the task - but differently:

```
-[ERROR]: Task failed: Module failed: chgrp failed: failed to look up group {{ kpg_group }}
+[ERROR]: Task failed: Failed to set group under <dest>: chgrp: invalid group: '{{ kpg_group }}'
...
 fatal: [target -> target2]: FAILED! => {"changed": false, "gid": 0, "group": "root", ... "path": "/tmp/kpg-work/tree/inner.txt", ...}
+fatal: [target -> target2]: FAILED! => {"changed": true, "msg": "Failed to set group under ..."}
```

**Why.** Real's attribute pass calls basic.py's `set_group_if_different`
(and `set_owner_if_different`) per member, which resolves the requested NAME
up front: `int(value)`, else `grp.getgrnam`/`pwd.getpwnam`, and on `KeyError`
a `fail_json(path=<that member>, msg='chgrp failed: failed to look up group
<name>')`. That `fail_json` never receives unarchive's `res_args`, so the
failure carries only `path` + `msg` + `add_path_info`'s stat block for the
first member of the listing, and no `changed` of its own - the executor's
default `false` is what a run displays even though the extraction before it
did change the tree. krikri handed the raw value to `chgrp`, which
answered with its own text, and reported `changed: true` because the blind
apply had run.

The fix resolves the name before probing/applying (basic.py's own order,
owner before group) and reports the same fail_json shape, and the error
block gains the `Module failed:` middle segment a module-level `fail_json`
gets. Like real, it only does that for a first listed member that is on
disk: `set_owner_if_different` lstats its member (`user_and_group`) before
resolving the name, so an unstatable one dies in `Unexpected error when
accessing exploded file.` instead.

**Fixture.** The round's failing task with what a localhost replay needs:
the sysvinit task before it dropped (its typo is a different divergence),
`delegate_to:`/bogus connection dropped, `src:`/`dest:` in the case's own
scratch tree with a one-member `archive.tar.gz` (six-byte `inner.txt`,
matching the round's fixture) checked in beside the playbook as `archive.b64`,
and `owner:` dropped because the round's `kpg_owner` only resolved to a name
on its reference hosts - the trigger is the group value.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6, as an unprivileged user: `add_path_info` reports the
extracted member's own uid/gid/owner/group, so the recording pins that
account's ids the same way 1818's does.
