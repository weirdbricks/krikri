# #2923 - include_role no_log does not censor the included: line

- Issue: https://github.com/weirdbricks/krikri/issues/2923
- Class: structured output (tier 2, no_log censoring): one missing
  ` => (item=(censored due to no_log))` suffix on an `included:` line;
  behaviour (which tasks run) is identical

**What diverged.** A non-looped `include_role:` with `no_log: true` prints
`included: r1 for localhost => (item=(censored due to no_log))` in real
ansible; krikri printed `included: r1 for localhost` with no suffix.
`include_tasks:` under the same no_log already matched (issue #805).

**Why.** Real's default callback renders both include lines through
`v2_playbook_on_include`, whose label comes from `_get_item_label` over the
IncludedFile's special vars; `process_include_results` puts
`original_task.no_log` into those vars for ANY no_log include, loop or not,
so the censored string is truthy even with no loop item to show. krikri's
`include_role` path only ever built its label from a loop item, so the
unlooped statement lost the suffix. It now uses the same
`included_line_item_label` helper as the include_tasks paths.
