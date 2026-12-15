# #2893 - include_tasks accepts task attributes real rejects

- Issue: https://github.com/weirdbricks/krikri/issues/2893
- Class: behaviour (exit code and output, load-time)

**What diverged.** `include_tasks:` with a keyword that is valid on an
ordinary task but not on a TaskInclude (`delegate_to:` here; also
`changed_when:`, `environment:`, `until:`, `connection:`, `port:` and
others) ran to completion on krikri (rc 0, `ok=2`) where ansible-core
aborts at load time with `'delegate_to' is not a valid attribute for a
TaskInclude` (rc 4, nothing on stdout).

**Why.** krikri's `TASK_INCLUDE_VALID_KEYWORDS` deliberately extended
real's `TaskInclude.VALID_INCLUDE_KEYWORDS` with the block/task keywords
its own parser already read, so the include line was accepted and
executed. The set now matches real's, with `listen:` split out into
`HANDLER_TASK_INCLUDE_VALID_KEYWORDS` because HandlerTaskInclude's own
allowlist is TaskInclude's plus `listen:`. A `with_<lookup>:` keyword is
still accepted - real rewrites a resolvable one into `loop:` before the
allowlist is consulted - and an unresolvable one stays refused.

`a.yml` never opens: real refuses the include while loading the tasks,
so the case ships no include target (same as #2161).
