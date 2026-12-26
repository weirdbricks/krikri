# #3568 - error chain of a flow-style task

- Issue: https://github.com/weirdbricks/krikri/issues/3568
- Task: a lookup load failure followed by a filter, written `- {name: ..., debug: {...}}`
- Class: tier 1 output (error chain)

**What diverged.** The issue's block-style task already matched after #3563;
what remained was not about lookups. krikri found the `name` and module keys
only at the start of a line, so a flow-style task lost its "Task failed."
record and the positions below it. A block task whose first key was neither
`name` nor the module lost the same record.

**Fixture.** `expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`. `when:` and `environment:` failures on flow tasks
are left out: krikri prints no chain for them, a separate locator.
