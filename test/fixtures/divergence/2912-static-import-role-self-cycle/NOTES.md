# #2912 - a static import_role that imports its own role

- Issue: https://github.com/weirdbricks/krikri/issues/2912
- Class: behaviour (a crash instead of a parse-time refusal)

**What diverged.** `import_role: {name: r1}` in a play, with
`roles/r1/tasks/main.yml` importing `r1` again: real ansible expands the
static import tree at playbook load with no cycle check, hits Python's
recursion limit inside `Role.load`, and refuses the whole run (rc=1, on
stderr, before any play output) with its role-recursion message and the
Origin of the `import_role` name value that closed the loop. krikri's
static preload silently skipped the re-entry and let the import run through
the runtime `include_role` path, which recursed until the stack overflowed
(rc=11), after the PLAY banner and with no `[ERROR]` line.

**Why.** The preload's in-flight chain guard now raises the same
`RoleDependencyCycleError` the meta-dependency cycle path uses, with the
Origin attached at the nested `import_role` statement, instead of
returning.
