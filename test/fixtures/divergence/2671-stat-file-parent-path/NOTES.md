# #2671 - a module's caught exception registered as its text, not ansible's projection

- Issue: https://github.com/weirdbricks/krikri/issues/2671
- Class: result shape (the registered result's `exception` key)
- Found by: a parity review of `stat`'s ENOTDIR branch against ansible-core
  2.21.6, after the same shape was fixed per module for slurp (#2624) and
  lineinfile (#2652)

## What diverged

`stat: path=/proc/version/x` makes stat(2) answer ENOTDIR, so stat.py
fail_json's with `msg=strerror` and `exception=<the OSError it caught>`. On
ansible-core 2.21.6 that exception is display-only: the [ERROR] block's chain
reads `... Not a directory: [Errno 20] Not a directory: b'/proc/version/x'`,
the fatal line keeps the bare `msg`, and the REGISTERED result carries the
literal `(traceback unavailable)` - the projection
`ansible/_internal/_templating/_transform.py`'s `error_summary` renders for a
message-chain event unless `DISPLAY_TRACEBACK` asks for a traceback
(`ansible/module_utils/basic.py`'s `fail_json`).

krikri's [ERROR] header already matched, but its registered result carried
the OSError text:

```
real  : "exception": "(traceback unavailable)"
krikri: "exception": "[Errno 20] Not a directory: b'/proc/version/x'"
```

The `[ERROR]` line being identical is what proves this was the engine's
exception-result model and not stat's wording: every native plugin that
fail_jsons a caught exception (stat, file, copy, template, unarchive,
lineinfile) spelled the text straight into the wire result, while slurp
(#2624) and lineinfile (#2652) each patched it per module. The projection now
lives once, in `PluginManager.normalize_module_result` - the single point
every module result passes through before `register:`/`when:`/display see it -
so the text moves to the display-only `_ansible_error_exception` key the
block composes from and the registered key keeps ansible's placeholder.

## Fixture

`/proc/version` is a regular file, so it can be used as a path COMPONENT on
any host: stat(2) answers ENOTDIR for every caller, the failing path never
exists, and the transcript therefore pins no uid, mode or size. The task
writes nothing.

`file-chown-exception` (this issue's other case) covers the same shape through
`FileAttrs.syscall_exception`, which copy/template/lineinfile/assemble share.
