# #2993 - print each loop item result before running the next item

- Issue: https://github.com/weirdbricks/krikri/issues/2993
- Class: tier 2 structured output - loop item result lines printed after later items' async callback lines.

## What diverged

For a looped `async:` task, real ansible's `TaskExecutor._run_loop` sends
each item's result callback immediately after that item's `_execute`, so the
item's `changed: ... (item=...)` line appears right after its own
`ASYNC OK` line and before the next item starts. krikri ran every item first,
collected all results, and only displayed them in `finish_looped_task` after
the whole loop, so all `ASYNC OK` lines came before all item result lines.

## Case

The issue's two-item async shell loop with `no_log: true` so both `ASYNC OK`
callback lines carry `jid=None` (the one spelling replayable against a
recording; the `sleep 0.2` job finishes within the first poll tick). The
same task without `no_log` differs only in the random jids.
