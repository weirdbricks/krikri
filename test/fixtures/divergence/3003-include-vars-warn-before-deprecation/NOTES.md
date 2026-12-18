# #3003 - include_vars result warnings print at the vars-apply point

- Issue: https://github.com/weirdbricks/krikri/issues/3003
- Role: `Akman.ioncube_loader` (rocky), round `round29958370`
- Evidence: `logs___1797501815/Akman_ioncube_loader/compare_cold.diff`
- Class: output gap (warning/deprecation block order)

## What diverged

`Akman.ioncube_loader`'s `include_vars: "{{ ansible_os_family }}.yml"` reads
an injected fact in its file argument and loads a vars file whose top level
carries the reserved name `handlers`. Real ansible-core 2.21.6 prints the
reserved-name `[WARNING]` first and the `INJECT_FACTS_AS_VARS` block second;
krikri printed the deprecation at argument-render time, ahead of the warning.

## Root cause (live-verified vs 2.21.6)

Real's include_vars action queues its vars through `PendingChanges`, applied
only when the task SUCCEEDS, and `warn_if_reserved` fires at that apply point
- not at load. The deprecations meanwhile ride each result's
`DeferredWarningContext` and display at that result's display point. That
gives two opposite orders:

- plain (non-looped) task: apply happens before the result display, so
  `[WARNING]` (apply) precedes the `[DEPRECATION WARNING]` blocks (display).
- looped shape (`loop:`, `with_first_found:` - a one-item loop): each item's
  deprecations display at its item result, while the warnings apply at the
  aggregate's success verdict - after every item - so the deprecation blocks
  precede the warnings.

A FAILED task prints no reserved-name warning at all: a loop whose later item
fails drops an earlier item's loaded-file warning, and `failed_when: true`
over a successful load suppresses it too.

## Fix

`execute_include_vars` collects the loaded files and prints their
reserved-name warnings at the success verdicts (`warn_reserved_include_vars`),
never on a failure path - which also covers the aggregate-failure rule: a
loop whose later item fails drops an earlier item's warning. The caught
failure prints its single trailing `...ignoring` after every item line (the
aggregate's own, never a per-item one). A plain task's deprecation reads are
held in a task-deprecation capture window and replayed at the result's
display point (behind the warnings); looped shapes keep read-time
deprecation emission, which matches real's item-display-before-apply
ordering.

## Case

The issue's task shape (fact-reading `include_vars:` file argument + a vars
file with a reserved top-level name) plus a two-item loop of the same shape
and a caught failing loop (pinning the dropped warning and the `...ignoring`
line): `expected.out` is `bin/krikri-capture-case`'s capture from
ansible-core 2.21.6. `ansible_system` stands in for `ansible_os_family` so
the loaded file name is stable on every host.
