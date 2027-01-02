# #4011 - Python int() owner/group ids above Int32

- Issue: https://github.com/weirdbricks/krikri/issues/4011
- Module: `ansible.builtin.file` (and the shared BasePlugin resolvers)
- Class: numeric owner/group id width

## What diverged

basic.py resolves `owner:`/`group:` with `try: int(value) except ValueError:
pwd.getpwnam(value)` (and `grp.getgrnam` for group). Python's `int()` is
unbounded, so `owner: "4000000000"` is a raw uid within `uid_t` and reaches
`os.lchown` (refused with EPERM as a non-root user). krikri's
`FileAttrs.python_int` multiplied the parsed magnitude with an Int32 sign and
clamped to Int32, so the id overflowed with `Arithmetic overflow` instead of
being passed to chown.

## Fixture

The playbook runs as the capturing non-root user so the chown to uid 4000000000
reaches the kernel and fails with `Operation not permitted`; a root runner
would succeed and produce a different (changed) transcript.
`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
