# #3573 - keyword failures of a flow-style task printed no chain

- Issue: https://github.com/weirdbricks/krikri/issues/3573
- Task: `- {name: w, ignore_errors: true, debug: {msg: x}, when: nope}`
- Class: tier 1 output (error chain)

**What diverged.** The keyword locators only found a key at the start of a
line, so `when:`, `failed_when:`, `changed_when:`, `until:`, `loop:`,
`assert`'s `that:` and `become_user:` written inside a flow mapping had no
Origin and the block was dropped.

**Fixture.** `expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`. The reserved-name warning for a flow `vars:` entry
is a warning-tier gap and is kept out of the case.
