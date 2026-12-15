# #2931 - include and import tasks ran (or refused with the wrong error) where real reports a conflicting action

- Issue: https://github.com/weirdbricks/krikri/issues/2931
- Class: behaviour (exit code and output, load-time)

**What diverged.** `include_tasks:`/`include_role:` carrying a stray sibling
key died with the include class's own `'x' is not a valid attribute for a
TaskInclude` wording where ansible-core reports
`conflicting action statements: include_tasks, apply`; `import_tasks:`/
`import_role:` with the same sibling ran the whole play (rc 0) where real
aborts at load time (rc 4, nothing on stdout). This case pins the
`include_tasks` + `apply:` row of the issue's table, the same root as the
still-open #2904.

**Why.** `ansible/playbook/helpers.py` runs
`ModuleArgsParser(task_ds).parse(skip_action_validation=True)` on every
non-block task BEFORE any include/import class is chosen, so every key that
is not a Task/Handler field attribute and does not start with `with_` is an
action candidate and a second one is the conflict, named in task-key order.
krikri dispatched the include family before its own equivalent module walk,
so the include allowlist answered instead (or nothing did, for the static
imports). The parser now replays that pass over the include family before
the import expansion and every include branch, which also puts the conflict
ahead of `static:`/`loop_with:`/`check_options` validation the way real does.

`a.yml` never opens: real refuses the include while loading the tasks, so
the case ships no include target (same as #2161 and #2893).
