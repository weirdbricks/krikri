# #3497 - handler loop-source failure uses the shared loop-error plumbing

- Issue: https://github.com/weirdbricks/krikri/issues/3497
- Class: code-quality refactor with parity fix (handler loop error shape)

**What diverged.** The handler path resolved an undefined `loop:` source
into a handler-shaped `when_error_result` without the regular-task loop
error chain, where real ansible prints the same `[ERROR]: Task failed: ...`
caused-by chain and prefixed fatal a task does. The shared
`prepare_loop_items` funnel now emits the same chain for both.

**Fixture.** Minimal notified handler with an undefined loop source and
`ignore_errors: true`; `expected.out` captured from pinned ansible-core
2.21.6.
