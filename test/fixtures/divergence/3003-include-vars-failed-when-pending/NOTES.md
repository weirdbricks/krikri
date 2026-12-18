# #3003 (audit follow-ups) - include_vars failed_when: verdicts and PendingChanges var visibility

- Issue: https://github.com/weirdbricks/krikri/issues/3003 (the audit that found these)
- Class: output gap + behavior gap (vars visibility), `include_vars` executor path

## What diverged (live-verified against ansible-core 2.21.6)

1. **`failed_when:` was ignored on the include_vars success path.** krikri
   printed `ok:` and carried on; real evaluates the clause over the load's
   own result like any task's, so `failed_when: true` after a successful
   load fails with `Task failed: Action failed: A 'failed_when' expression
   evaluated to 'True'.` - `[ERROR]` block, `fatal: ... => {...}` dump
   carrying the loaded `ansible_facts`, and `...ignoring` under
   `ignore_errors:`.
2. **The loaded vars survived a failed verdict.** Real's include_vars
   action queues its vars through `PendingChanges`
   (`register_host_variables(results, VariableLayer.INCLUDE_VARS)`), which
   the strategy's `_process_pending_results` walk applies ONLY in its
   non-failed branch - so a `failed_when: true` over a successful load
   leaves the keys undefined for later tasks, and a loop whose aggregate
   fails (a per-item `failed_when:`, or a later item's load failure) drops
   EVERY item's load, earlier successful ones included. krikri wrote the
   vars at load time and kept them.
3. **The clauses see the just-loaded keys** (`failed_when: foo == 1` reads
   the load): task_executor reflects the queued layer into task_vars right
   after the action returns, before the changed_when:/failed_when:
   evaluation.

## Root cause

`execute_include_vars` (and the `dir:` walk) wrote the loaded vars into the
host store at LOAD time and never ran the result through the
changed_when:/failed_when: pipeline at all - the success path booked `ok:`
unconditionally. Real's order is: queue the layer, evaluate the clauses
over the result, then apply-or-drop the layer by the final verdict.

## Fix

Each load now builds real's own success result (`changed`/`ansible_facts`/
`ansible_included_var_files`, wrapped under the truthy `name:` key), runs
`apply_changed_failed_when` over it, and only a NON-failed verdict commits
the queued layer (`commit_include_vars_pending` - the vars-apply point) and
prints the reserved-name warnings. A failed verdict displays the ordinary
failed result (block + fatal dump + `...ignoring`) and books its stats with
the layer dropped. The looped shape queues per item (each item's layer is
reflected into the loop's running task vars like real's
`TaskContext.update_task_vars`, so later items see earlier loads) and
commits the whole layer at the aggregate's success verdict only.

## Case

The audit's shapes: `failed_when: true` over a successful load + a
visibility probe, `failed_when: false` with its register dump, a two-item
loop whose first item fails its `failed_when:` (pinning the dropped vars of
BOTH items and the aggregate register's `One or more items failed` shape),
a `failed_when: false` over a missing `name:`-scoped file (the suppressed
register's 2.21 field-led shape), and a with_first_found: load failure
under `ignore_errors:` (pinning the aggregate's trailing `...ignoring`).
`expected.out` is `bin/krikri-capture-case`'s capture from ansible-core
2.21.6.
