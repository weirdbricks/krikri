---
# steamulo.restic: include_tasks create_script.yml

- issue: #2998
- role: steamulo.restic (0.8.0, from galaxy)
- round: round29958228
- phase: cold and warm (block 13 / warm block 8)
- task: include_tasks
- divergence: bytes differ (1466 B ansible, 1454 B krikri)
- round versions: krikri 0.9.3931 (debug), ansible-playbook [core 2.21.6]

The task's `when:` is an outer `and` chain whose first operand is a
parenthesized `or` sub-chain. With restic_folders and restic_stdouts both empty
lists and restic_repositories an empty dict, the inner `or` returns
restic_stdouts' `[]`, and the outer `and` stops there and returns that same
list. ansible's data lineage names restic_stdouts' defining site; krikri's
deciding-operand walk saw both `or` and `and` in the raw text and bailed out to
the `when:` token.

## Divergent block

```
ansible: ... Conditional result (False) was derived from value of type 'list' at '<WORK>/roles/steamulo.restic/defaults/main.yml:27:17'. Conditionals must have a boolean result.
krikri:  ... Conditional result (False) was derived from value of type 'list' at '<WORK>/roles/steamulo.restic/tasks/main.yml:19:9'. Conditionals must have a boolean result.
```

## Corpus fit

`expected.out` is captured from real ansible-core 2.21.6 by
`bin/krikri-capture-case`. The role ships its real `defaults/main.yml` (so
`restic_stdouts: []` keeps line 27, column 17) and only the failing task from
`tasks/main.yml` - the conditional fails before `create_script.yml` could be
included, and the role's remaining tasks need a real host.
