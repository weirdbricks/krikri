# #3597 - default() after a filter whose input holds an undefined value

- Issue: https://github.com/weirdbricks/krikri/issues/3597
- Task: filter input is a list/dict holding an undefined value, followed by
  `default('D')` or rendered directly
- Class: tier 1 behaviour (the propagated undefined reaches `default()` and
  the task fails when nothing consumes it)

**What diverged.** krikri rendered the undefined member as a placeholder
(`[Undefined, 'b']`, `,b`, `[null, "b"]`) and ran the filter on it, where
ansible's filter result is undefined so a following `default()` applies; the
same propagated undefined also flows through set_fact, when, loop, block
tags, template files, tests and map/select/reject, while `length` does not
read members.

**Fixture.** Includes a .j2 template, registered command output and an
`!unsafe` value whose `{{ }}` text must stay literal.
