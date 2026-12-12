# 2663 - a bad `throttle:` must fail at the first QUEUED task, not after
# the tasks krikri walks past

- Issue: https://github.com/weirdbricks/krikri/issues/2663
- Playbook: a kpg round's generated chaos playbook, whose play-level
  `throttle:` carried a typo (`kpg-many`) next to when:-guarded tasks.

## What diverged

ansible-core converts a task's effective `throttle:` in the strategy, as it
queues that task for a host - BEFORE the worker post-validates the task or
evaluates its `when:`. The queued task is a real task, so a when:-false
block's children and a when:-false `include_tasks:` are queued (and their
banners printed) exactly like any other; the failure lands at the FIRST such
banner and the run stops there.

krikri's own conversion sat at the same dispatch point for ordinary tasks,
but the paths that print their skips from somewhere else never reached it:
a when:-false block printed every child's `TASK [...]`/`skipping:` pair
(`print_skipped_tasks`) and a when:-false `include_tasks:` printed its
`skipping:` lines, and only the next task the loop actually dispatched
raised the error. The result was the same fatal block preceded by one
`skipping:` line per task and host.

## What this case pins

Two local hosts (`h1`, `target2`, the names the round's inventory used), a
play-level `throttle: kpg-many`, one when:-false block with two guarded
tasks and a task after it. Real's transcript is the play banner, the first
guarded task's banner and the keyword error - no `skipping:` line, no
`TASK [Second guarded task]`, no `TASK [Never reached]`, no recap.

The error wording is real 2.21.6's own dispatch-time message
(`Failed to convert the throttle value to an integer: ...`); the issue's
body quotes the `Error processing keyword 'throttle'` shape instead, which
is what real reports for a value that only the task post-validation's
stricter conversion refuses (a float such as `{{ 2.5 }}`), not for a
literal string. Nothing here touches the machine: both guarded tasks would
only echo.

`expected.out` is real ansible-playbook 2.21.6's transcript for this
playbook and inventory (`bin/krikri-capture-case`), never krikri's own
output. Its exit code is 1, which the corpus does not compare - only the
transcript.
