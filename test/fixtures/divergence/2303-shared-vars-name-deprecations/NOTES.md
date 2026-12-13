# 2303 - two tasks sharing one task-level `vars:` name

Issue: https://github.com/weirdbricks/krikri/issues/2303

## What diverged

Two `include_*` tasks in one role both declare a task-level `vars:` value
named `params` whose `files:` list reads `ansible_distribution` and
`ansible_os_family` (top-level facts). Each feeds it to
`loop: "{{ query('first_found', params) }}"`.

The first include (`include_vars`) matches a file, so the role's own
`include_vars` re-render of `params` runs after its loop consumed the first
batch of readings. Those leftover readings stayed pending under the name
`params`; the second task's pre-render appended to them, so its replay hit
the first task's origin (`tasks/main.yml:13:11`), which was already deduped.
The second task's own block (`tasks/main.yml:31:11`) was lost.

Real ansible-core 2.21.6 prints ONE INJECT_FACTS_AS_VARS block per task:
`tasks/main.yml:13:11` for the first and `tasks/main.yml:31:11` for the
second.

The pending-readings record is now keyed by the declaring task, so a
different task's `vars:` render replaces the leftovers instead of appending
to them.

## Fixture

`playbook.yml` runs a trimmed copy of the role: the two shared-name include
tasks verbatim, the `include_vars` / `include_tasks` default and debian files
the first-found lookups match, and the trailing debug task.
