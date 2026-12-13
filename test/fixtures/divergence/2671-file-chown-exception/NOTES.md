# #2671 - a refused chown's OSError registered as its text, not ansible's projection

- Issue: https://github.com/weirdbricks/krikri/issues/2671
- Class: result shape (the registered result's `exception` key)
- Found by: a parity review of `file`'s owner:/group: failure against
  ansible-core 2.21.6, after the same shape was fixed per module for slurp
  (#2624) and lineinfile (#2652)

## What diverged

`file: path=/proc/version owner=nobody` reaches basic.py's
`set_owner_if_different`, whose chown(2) procfs refuses for every caller, so
the module fail_json's with `msg='chown failed'` and `exception=<the OSError>`.
On ansible-core 2.21.6 that exception is display-only (see the sibling
`2671-stat-file-parent-path` case): the [ERROR] block's chain reads
`... chown failed: [Errno 1] Operation not permitted: b'/proc/version'`, the
fatal line keeps the bare `msg`, and the registered result carries the
literal `(traceback unavailable)`.

krikri's [ERROR] header already matched, but its registered result carried
the OSError text:

```
real  : "exception": "(traceback unavailable)"
krikri: "exception": "[Errno 1] Operation not permitted: b'/proc/version'"
```

The projection now happens once in the engine
(`PluginManager.normalize_module_result`), and #2652's per-module patch in
lineinfile (an explicit placeholder plus `_ansible_error_exception`) is gone.

## Fixture

procfs refuses a chown of `/proc/version` for every caller, and its stat block
is identical on every host (uid 0, gid 0, mode 0444, size 0), so the
transcript does not depend on the recording user's own name or ids - the
fixture issue #2343's chgrp case and #2652's lineinfile case already use. The
replay skips under root, where some kernels let a privileged chown through.

copy/template/assemble reach the same helper (`FileAttrs.syscall_exception`)
but need an unprivileged runner AND a stat block naming the recording user, so
their shapes are in `live/cases.txt` rather than here.
