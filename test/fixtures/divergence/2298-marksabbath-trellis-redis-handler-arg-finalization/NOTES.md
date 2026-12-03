# #2298 - a handler whose args fail finalization lost its [ERROR] chain

- Issue: https://github.com/weirdbricks/krikri/issues/2298
- Role: `marksabbath.trellis_redis` (ubuntu host, round `logs___1796333957`,
  round29938933)
- Class: output gap (missing [ERROR] block ahead of a failing handler's fatal line)

**What diverged.** The role notifies its `Restart php-fpm` handler, whose
`name: php{{ php_version }}-fpm` references a variable the role never
defines (nothing in `defaults/main.yml` sets `php_version`). ansible-core
2.21.6 fails the handler at task-arg finalization and prints its usual
three-stanza chain - `[ERROR]: Task failed: Finalization of task args ...`,
the task's own Origin, `<<< caused by >>>`, the module-key Origin, another
`<<< caused by >>>`, then the undefined-name Origin - under the RUNNING
HANDLER banner and ahead of the fatal line. krikri printed the identical
fatal line and nothing above it (285 B vs 1071 B in the round's
`compare_cold.diff`), because the handler's arg-substitution rescue built
the failed result directly (`finalization_failure_json`) without ever
emitting the chain a regular task's identical rescue emits.

**Fixture.** The role's `handlers/main.yml` is copied verbatim; the play is
a localhost task that changes and notifies the failing handler, so the
handler runs without any apt/service call (the failure happens before the
module executes, and no host state is touched). `inventory.ini` pins the
interpreter so real's discovery warning stays out of the transcript.

**Fix.** The handler's arg-substitution rescue now emits the same
`emit_finalization_error_block` chain a regular task's rescue does, which
prints it directly under the RUNNING HANDLER banner (a handler's result is
displayed immediately after, so there is no batch group to defer past) and
dedups a looped handler's repeats through the shared formatted-text set.
