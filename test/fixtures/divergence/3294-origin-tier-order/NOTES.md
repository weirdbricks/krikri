# #3294 - origin scans merged var layers in the wrong tier order

- Issue: https://github.com/weirdbricks/krikri/issues/3294
- Class: output gap (the [ERROR] chain innermost Origin / winning value)

## What diverged

`plain_key` is defined in both the role defaults
(`{{ missing_default_plain }}`) and the play vars
(`{{ missing_playvar_plain }}`). Real ansible-core 2.21.6 merges
role defaults at the LOWEST tier, below play vars, so the play-var
definition wins: the task fails with `'missing_playvar_plain' is
undefined` and the chain's innermost stanza points at the playbook's
play-var line.

```text
'missing_playvar_plain' is undefined
Origin: <WORK>/playbook.yml:5:16
```

`value_failure_var_origin` merged play vars FIRST and role defaults
over them, so its scan found the defaults definition's message
instead, matched nothing, and krikri dropped the innermost stanza
entirely (the chain stopped at the `msg:` value). The same inverted
order (play vars first, own role vars before play-wide role vars)
was hand-synced into `bool_keyword_lineage_origin`,
`merged_role_var_layers`, `vault_value_failure_origin`,
`play_level_vars_context` and `var_origin_for`'s role-var tiers,
each claiming to mirror the others.

## What this case pins

The minimal defaults-vs-play-vars overlap, captured from real
ansible-core 2.21.6 with `bin/krikri-capture-case` (never from
krikri). All origin scans now merge through one shared helper
(`merge_author_var_layers`) in real's order: play-wide defaults,
own defaults, play vars, own role vars, play-wide role vars, task
vars, -e. Host-scoped layers (vars_files, include_vars) still merge
around that core at their own tiers.
