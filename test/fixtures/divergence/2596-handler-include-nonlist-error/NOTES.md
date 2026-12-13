# #2596 - a handler's include_tasks: non-list file uses the same fatal shape

- Issue: https://github.com/weirdbricks/krikri/issues/2596
- Class: handler include load failure (included file not a task list)

**Verified against real ansible-playbook 2.21.6** (capture tool above),
which is what `expected.out` was recorded from.

A handler's `include_tasks:` goes through the same `_load_included_file`, so
its non-list failure prints the same `[ERROR]:` + `Origin:` block on STDOUT
and a `changed`+`msg` fatal line. krikri's handler path still emitted the
2.19-era shape: `{"changed": false, "include": ..., "reason": ...}` plus an
`[ERROR]` block on stderr after the run.

