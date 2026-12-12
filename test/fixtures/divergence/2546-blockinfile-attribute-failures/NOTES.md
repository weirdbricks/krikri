# #2546 - blockinfile's file-common owner:/group:/mode: pass

- Issue: https://github.com/weirdbricks/krikri/issues/2546
- Module: `ansible.builtin.blockinfile`
- Class: behaviour + result shape (krikri reported success where real fails;
  failure results and the attribute diff lost what basic.py attaches)

## Where this came from

The issue is the kpg-playbook coverage review: blockinfile was the highest
absolute divergent count among the open coverage issues, and every one of
those rows came from a single run whose only diff was the reference image's
own `CryptographyDeprecationWarning: DSA is deprecated` line on stderr
(signature `5a493230d933`, shared with six other modules and masked since -
issue #2185). Re-running the recorded chaos shapes against ansible-core
2.21.6 at HEAD found the gap below instead: the chaos corpus writes
`owner:`/`group:`/`mode:` onto blockinfile tasks (`Jinja on t0:owner`,
`Typo on t0:mode`, ...), and blockinfile's hand-rolled attribute pass was a
stale copy of the one lineinfile had before #983/#2652.

## What diverged

blockinfile runs basic.py's `set_fs_attributes_if_different` unconditionally
after the write (`check_file_attrs`), and every setter there answers with
`fail_json(path=..., ...)`:

- a refused `chown(2)`/`chgrp(2)` was `rescue nil`-ed, so a non-privileged
  task real Ansible fails outright reported `changed: true` and ran on
  through tasks ansible never reaches;
- an unresolvable `owner:`/`group:` name failed with the right msg but
  dropped `path` and `add_path_info`'s stat block from the fatal line and
  from the registered result;
- a symbolic `mode:` (`go-rwx`) was silently ignored (real chmods it), and
  the attribute diff entry plus the "and ownership, perms or SE linux
  context changed" msg suffix that `check_file_attrs` reports were gated on
  `--diff`;
- the setters ran in the wrong order (mode before owner), which is
  observable: a task whose `owner:` is rejected leaves the mode untouched in
  real Ansible.

```
 real (and krikri now):
 fatal: [localhost]: FAILED! => {"changed": false, "gid": 0, "group": "root", "mode": "0444", "msg": "chown failed", "owner": "root", "path": "/proc/version", "size": 0, "state": "file", "uid": 0}
 real (and krikri now), a create + symbolic mode:
 "msg": "File created and ownership, perms or SE linux context changed", "diff": [..., {"before": {"mode": "0644"}, "after": {"mode": "0600"}, ...}]
```

## Fixture

`/proc/version` is the attribute-failure target: procfs refuses chown/chgrp
for every caller, and its stat block is identical on every host (uid 0, gid
0, mode 0444, size 0), so the recording does not depend on the recording
user's own name or ids - the same target issue #2652's lineinfile case and
#2343's chgrp case use. `state: absent` with a marker the file does not
contain leaves the content alone, so the only thing that happens is the
attribute pass. The replay skips under root, where a privileged chown of a
procfs file is not refused on every kernel.

The symbolic-mode task creates `{{ playbook_dir }}/symbolic.txt` (so the
paths land under `<WORK>`) and asks for `go-rwx`, which leaves 0600 from any
umask's creation mode; `umask.txt` pins 022 so the recorded before-mode
(0644) is the same everywhere. The setter ORDER is not expressible here: its
stat block names the running user's own uid/gid/owner/group, which no
recording can pin, so it is covered in-process by
`test/integration/blockinfile_test.cr`.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
