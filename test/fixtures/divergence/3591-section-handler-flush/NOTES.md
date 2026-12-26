# #3591 - handlers are not flushed after pre_tasks and tasks

- Issue: https://github.com/weirdbricks/krikri/issues/3591
- Class: tier 1 behaviour (handlers ran after the sections that follow them)

**What diverged.** krikri flushed once, at the end of the play, with a second
pass for handlers notified by a later handler. Real compiles a flush after
each of the three sections, empty ones included, and has no second pass: such
a handler waits for the next flush. A second `serial:` batch also printed no
PLAY banner.
