# #1985 - include_vars non-dict message must quote the path

- Issue: https://github.com/weirdbricks/krikri/issues/1985
- Role: `CoffeeITWorks.ansible_role_nagios` (round `logs___1795896306`)
- Class: output gap (fatal result `message` wording)

**What diverged.** The role's `tasks/main.yml` runs `- include_vars:
load-variables.yml`, and that role task file is a task list, so ansible's
`include_vars` action refuses it. ansible-core builds the text with
`f"{filename!r}"` (Python's repr of the path), which always quotes it:

```text
'servers/<WORK>/roles/CoffeeITWorks.ansible_role_nagios/tasks/load-variables.yml' must be stored as a dictionary/hash
```

krikri printed the same sentence with an unquoted path. The fix reuses the
existing Python-repr-of-a-string helper, which also covers the double-quote
and escape cases a plain `'...#{path}...'` would get wrong.

**Fixture.** The role's failing task (`tasks/main.yml`) and its
`tasks/load-variables.yml` verbatim; the rest of the role is trimmed because
the run never gets past the first task.
