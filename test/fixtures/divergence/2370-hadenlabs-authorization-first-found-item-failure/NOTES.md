# #2370 - hadenlabs.authorization: a with_first_found: include_vars: miss

- Issue: https://github.com/weirdbricks/krikri/issues/2370
- Role: `hadenlabs.authorization` (ubuntu, round `round29941543`)
- Class: behavioural bug (the failing task's result line shape)

## What diverged

`tasks/include_vars.yml` loads the OS-specific vars file through a
`with_first_found:` list. On Ubuntu the role ships `vars/Debian.yml` (capital
D) and `vars/main.yml` but no lowercase `vars/debian.yml`, so first_found falls
through to `main.yml` and the `include_vars: '{{ansible_os_family | lower }}.yml'`
value - `debian.yml` - matches nowhere.

Real ansible-core 2.21.6 turns the found candidate into a one-item loop, so it
reports the load failure on that ITEM and prints no task-level fatal at all:

```
failed: [host] (item=<role>/vars/main.yml) => {"ansible_facts": {},
  "ansible_included_var_files": [], "ansible_loop_var": "item",
  "changed": false, "item": "<role>/vars/main.yml", "message": "Could not find
  or access 'debian.yml' ...", "msg": "Task failed: Action failed: Unknown
  error."}
```

krikri printed the task-level `fatal: [host]: FAILED! => {...}` instead: no
`item`/`ansible_loop_var` bindings, and an extra `fatal:` line real never
prints. The `message` text (Searched-in list included) already matched.

## Why

The with_first_found: branch of `execute_include_vars` reported a missing file
through `finish_include_vars_failure` (the non-loop shape), while its not-a-
dictionary and parse-error neighbours already knew a found candidate is a
one-item loop. Every one of those load-failure exits now goes through one
helper, `display_include_vars_load_failure`, which picks the item line whenever
first_found produced a candidate.

## What this case pins

The role's own `tasks/include_vars.yml` statement verbatim, imported by a
`tasks/main.yml` that mirrors the role's first `import_tasks:`, over a role
shipping the same `vars/` layout (`main.yml` and `Debian.yml` only). The
`ansible_os_family` fact the statement templates is supplied as a play var so
the case needs no fact gathering. `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6.
