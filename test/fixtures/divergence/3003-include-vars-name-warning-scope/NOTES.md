# #3003 (audit follow-up) - include_vars `name:`-scoped reserved-name warnings

- Issue: https://github.com/weirdbricks/krikri/issues/3003 (the audit that found this)
- Class: output gap (warning scope + Origin), `include_vars` vars-apply point

## What diverged (live-verified against ansible-core 2.21.6)

Real's strategy applies an include_vars load with
`VariableManager.set_host_variable(target, var_name, var_value)` per stored
top-level NAME, and `warn_if_reserved` fires on that name - so a
`name:`-scoped load stores exactly one variable (the name: value) and warns
only for it, with the name: VALUE token as the warning's Origin. The file's
own reserved top-level keys never become variable names, so they never warn.

- `include_vars: {file: ..., name: scoped}` over a file carrying a reserved
  `handlers:` key: real 0 warnings, krikri 1 (the file key's).
- `include_vars: {file: ..., name: handlers}`: real 1 warning, its Origin at
  the `name: handlers` value token in the TASK; krikri warned for the file
  key at the file's position instead (and deduped against the plain load
  below, hiding a second divergence).
- an unscoped load warns per reserved file key at the key's own position
  (unchanged, pinned here for contrast).
- a `failed_when: false` over a missing `name: handlers` file still defines
  the name as an empty hash at the vars-apply point - and so still warns at
  the name: token.

## Root cause

`warn_reserved_include_vars` walked the loaded FILE's keys at the vars-apply
point. Real warns per stored variable NAME at that same point - one name for
a `name:`-scoped load (the name: value), the file's keys otherwise.

## Fix

The apply-point warn now dispatches on the load's shape: a `name:`-scoped
load warns for the name value only (located at its own value token in the
task's YAML, deepest `name:` key whose text matches - the task title shares
the key name), a truthy non-string `name:` (stored under a native key)
warns nothing, and an unscoped load keeps the per-file-key warning.

## Case

The four shapes above in one play, with `expected.out` captured from
ansible-core 2.21.6 via `bin/krikri-capture-case`.
