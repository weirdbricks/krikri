# 4013 - file owner/group with Unicode decimal digits misrouted to a name lookup

- Issue: https://github.com/weirdbricks/krikri/issues/4013
- Class: file-attribute owner:/group: id resolution (shared FileAttrs.python_int)

## What diverged

basic.py tries `pwd.getpwuid(int(owner))` before a name lookup, and CPython
`int()` accepts any Unicode decimal digit (category Nd), so
`owner: "\u0661\u0662"` is uid 12. krikri's `FileAttrs.python_int` accepted
only ASCII digits (and ASCII whitespace), so it fell through to the user-name
lookup and failed with `chown failed: failed to look up user ١٢` instead of
attempting the chown, which fails `[Errno 1] Operation not permitted` for an
unprivileged runner.

## Fixture

The task is the issue's minimal playbook, with the scratch file placed under
`{{ playbook_dir }}` so the path normalizes to `<WORK>/own3`. The chown fails
EPERM as the non-root test user; the expected transcript was captured with
`bin/krikri-capture-case` from ansible-core 2.21.6 (same runner env as the
other owner-failure cases: uid 1000, group labros).
