# #3577 - an undefined value was accepted in a block tag that calls a lookup

- Issue: https://github.com/weirdbricks/krikri/issues/3577
- Task: `{% %}` text holding a lookup and an undefined filter argument, test
  argument, function argument, operand or attribute
- Class: tier 1 behaviour (wrong value instead of a failed task)

**What diverged.** The strict undefined probe was skipped for such text so the
lookup would not run twice. The probe now runs and hands its lookup results to
the render behind it.

**Fixture.** The `pipe` commands append to `cnt_*` files and the last tasks
show each ran exactly once, including one held by a variable.
