# #3571 - a failing lookup in environment: lost the keyword chain

- Issue: https://github.com/weirdbricks/krikri/issues/3571
- Task: `command:` with `environment: {A: "{{ lookup('file', '/nonexist') }}"}`
- Class: tier 1 output (fatal msg and error chain)

**What diverged.** Only an undefined name was wrapped as "Error processing
keyword 'environment'"; a lookup or filter that raised reported its own text.
The chain also knew only the task's own value, so a block or play layer lost
it, and the list form was kept as one string instead of one layer per element.

**Fixture.** `expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`: task, block, play, role and handler `environment:`,
dict, string, list and flow forms, and a list form that succeeds.
