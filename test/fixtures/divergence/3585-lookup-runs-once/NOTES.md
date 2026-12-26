# #3585 - a lookup in `when:`/`until:` ran more than once per evaluation

- Issue: https://github.com/weirdbricks/krikri/issues/3585
- Task: side-effecting `lookup('pipe', ...)` in conditions, loop conditions,
  `until:`, `changed_when:`/`failed_when:`, `assert:` and templated variables
- Class: tier 1 behaviour (command with side effects ran too often; an `until:`
  counting its own calls stopped too early)

**What diverged.** Strict probes and repeated passes each executed the lookup
again. Results are now shared within one condition/attempt evaluation; a
failing lookup still runs once and fails. `q()` returning a list fails the
conditional type check, and untrusted lookup/command output stays text.
