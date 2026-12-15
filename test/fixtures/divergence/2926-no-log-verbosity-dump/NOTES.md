# #2926 - no_log ok/changed/skipping result dumps were not censored at -v

- Issue: https://github.com/weirdbricks/krikri/issues/2926
- Class: tier 2 structured output (`no_log` censoring of `-v` result dumps)

**What diverged.** Under `-v`, real ansible dumps a `no_log` task's result as
the censored payload for `ok:`/`changed:` (and per loop item), and as the same
censored payload for `skipping:` lines. krikri printed the status line with no
dump for ok/changed, and the uncensored skip result for skipped tasks.

**Why.** `ResultDisplay` treated `no_log` as "status line only, nothing else"
and the skip-dump helpers had no `no_log` input. ansible-core's callback
censors the result before dumping it, keeping `"changed"` only when the source
result carried one (debug's action result omits it).
