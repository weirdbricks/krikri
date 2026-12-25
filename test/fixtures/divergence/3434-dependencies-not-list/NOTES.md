# #3434 - `dependencies:` given as a string instead of a list

- Issue: https://github.com/weirdbricks/krikri/issues/3434
- Role shape: `subject`, whose meta/main.yml is `dependencies: m_dep_ok` (a string)
- Reached through a play-level `roles:` entry

**What diverged.** Krikri silently ignored a non-list `dependencies:` value and ran
the role (rc=0). Real ansible refuses it at load time with "Expected role
dependencies to be a list." and an Origin at the `dependencies:` key, rc=4.

**Fix.** `meta_dependencies` refuses any non-null, non-list value with that message
and the key's Origin. A null `dependencies:` stays "no dependencies", as real does.
