# #2837 - the role-not-found message formats the role name with Python's repr

- Issue: https://github.com/weirdbricks/krikri/issues/2837
- Found while confirming the issue's wording claim, in the same message

**What diverged.** ansible-core's `RoleDefinition._load_role_path` raises
`f"The role {role_name!r} was not found in: {':'.join(searches)}"` - the name
goes through Python's `repr`, which picks its quote character and escapes the
string. krikri interpolated the name between two literal single quotes, so:

- a name containing `'` (and no `"`) prints `The role "missing'role" ...`
  under real, but `The role 'missing'role' ...` under krikri;
- a backslash doubles under real (`back\\slash`) and stayed single under
  krikri.

Every emitter shares `RoleNotFoundMessage`, so all of them (a play's
`roles:`, `include_role:`, `import_role:`, a meta/main.yml dependency, a
collection playbook, krikri-lint's syntax-check line) carried the same wrong
punctuation. The fix reuses the repr implementation already shared by
loop-item labels and the `register:` refusal (issue #1218), so ordinary names
print unchanged.

**Fixture.** The issue's repro with exactly the name shape that exposes the
gap: `roles: - "missing'role"`. `expected.out` is `bin/krikri-capture-case`'s
capture from ansible-core 2.21.6 (the double quotes in it are real's Python
repr, not krikri's output); `exit_code.txt` pins the refusal's rc=1. `env.txt`
only silences the recording box's cryptography DSA import warning, which is a
property of that wheel rather than of the message.
