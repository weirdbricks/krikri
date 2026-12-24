# #3290 - quoted literal made an unreachable sibling var look reachable

- Issue: https://github.com/weirdbricks/krikri/issues/3290
- Class: output gap (the failing task's [ERROR] chain)

## What diverged

Two role defaults fail with the same message, `real_var: '{{ missing_3290 }}'`
and `sibling_var: '{{ missing_3290 }}'`. The failing task reads `real_var`
for real, and mentions `sibling_var` only inside quoted literals:

```yaml
- debug:
    msg: "{{ real_var }} {{ ['sibling_var'] | select('search', 'sibling_var') | list | first }}"
```

Real ansible-core 2.21.6 follows the chain to the innermost stanza and
points it at `real_var`'s definition:

```
'missing_3290' is undefined
Origin: <WORK>/roles/quotedrole/defaults/main.yml:1:11
```

krikri suppressed that stanza. Its `candidate_reachable_keys` BFS
re-implemented the reachability scan of
`transitively_referenced_var_keys`/`scan_var_references` without the
quoted-literal stripping (`'...'`/`"..."` blanked before scanning), so the
quoted `'sibling_var'` arguments counted as references, `sibling_var`
looked reachable, both candidates survived the exactly-one-match filter,
and the real origin was dropped as ambiguous.

## What this case pins

The minimal two-candidate case from the issue's "To confirm" step, against
real `ansible-playbook` 2.21.6. `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6 (never from
krikri). `candidate_reachable_keys` now delegates to the shared
`transitively_referenced_var_keys` BFS, quoted stripping included.
