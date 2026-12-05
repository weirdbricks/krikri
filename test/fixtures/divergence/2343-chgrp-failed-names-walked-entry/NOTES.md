# #2343 - elan.monitoring_promtail: a refused chgrp reports the walked entry

- Issue: https://github.com/weirdbricks/krikri/issues/2343
- Role: `elan.monitoring_promtail` (rocky, round `logs___1796423394`)
- Class: output gap (failure message wording and the result's path/stat block)

## What diverged

The role's "make adm group own /var/log on RedHat" task runs
`file: path=/var/log group=adm recurse: true`. In the round's container the
top directory's chgrp succeeded and the walk then died on a symlink entry
whose target is not chownable by the container's root (`/dev/null`, owned by
an unmapped host uid). Real ansible printed

```
[ERROR]: Task failed: Module failed: chgrp failed
fatal: [testhost]: FAILED! => {"changed": false, "gid": 65534, "group": "nobody", "mode": "0666", "msg": "chgrp failed", "owner": "nobody", "path": "/dev/null", "size": 0, "state": "file", "uid": 65534}
```

while krikri said `chown failed: [Errno 1] Operation not permitted:
b'/var/log'` and dumped the stat block of the task's OWN path `/var/log`.
Two independent bugs, both in the file-common attribute setters:

1. **Wording.** basic.py's `set_owner_if_different` calls
   `fail_json(msg='chown failed', exception=ex)`, but
   `set_group_if_different` calls `fail_json(msg='chgrp failed')` and throws
   the OSError away - so a refused chgrp carries no errno text at all. krikri
   labelled both syscalls "chown" and always attached the OSError.
2. **Which path.** file.py's `recursive_set_attributes` swaps each walked
   entry's path into the module's `file_args` before calling the setters, so a
   walk failure's `fail_json(path=...)` - and the stat block `add_path_info`
   merges onto it - names the ENTRY that failed, not the task's path. (A
   followed symlink entry resolves one level first, `os.path.join` of the walk
   root and `os.readlink`, which is how the round reached `/dev/null`.)
   krikri's rescue always re-resolved the task's own path.

## What this case pins

The role's failing task verbatim, plus two scaffold tasks that build an
equivalent tree inside the scratch copy: a directory whose single walk entry
is a symlink to `/proc/version`, a path no kernel lets any user chgrp. The
walk therefore dies on the link's TARGET, so both the wording (bare
`chgrp failed`, no errno) and the reported path/stat (`/proc/version`, a
regular root-owned file) are pinned.

`/var/log` itself cannot be the replay target: as root the chgrp succeeds and
the walk would really regrant the host's whole log tree. For the same reason
the recording needs an unprivileged run - a privileged one can chgrp the
link's target in some environments - so the replay skips itself under root.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
