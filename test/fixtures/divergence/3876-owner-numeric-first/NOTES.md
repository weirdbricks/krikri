# #3876 - owner/group resolvers do name lookup before Python int()

- Issue: https://github.com/weirdbricks/krikri/issues/3876
- Module: `ansible.builtin.file` (and the shared BasePlugin resolvers)
- Class: owner/group lookup order

## What diverged

basic.py resolves `owner:`/`group:` with `try: int(value) except ValueError:
pwd.getpwnam(value)` (and `grp.getgrnam` for group), so every form Python's
base-10 `int()` accepts - `"05"`, `" 7"`, `"+7"`, `"1_0"`, `"-1"` - is an id
and never a name lookup. krikri looked the string up as a user/group name
first and only accepted `\A\d+\z`, so `owner: "05"` failed with "failed to
look up user 05" where real Ansible resolved uid 5 and attempted the chown.

## Fixture

The playbook runs as the capturing non-root user so the chown to uid 5
reaches the kernel and fails with `Operation not permitted`; a root runner
would succeed and produce a different (changed) transcript.
`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
