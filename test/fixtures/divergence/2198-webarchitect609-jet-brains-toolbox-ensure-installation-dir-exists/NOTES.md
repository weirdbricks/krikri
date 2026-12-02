# webarchitect609.jet_brains_toolbox: Ensure installation dir exists

- issue: #2198
- role: webarchitect609.jet_brains_toolbox (3.0.0)
- round: round29936379
- phase: cold and warm (block 4)
- task: Ensure installation dir exists
- divergence: bytes differ (1527 B ansible, 1311 B krikri)
- round versions: krikri 0.9.3358 (debug), ansible-playbook [core 2.21.6]

The role's block declares `when: toolbox_install_for_user | length` and its
own default `toolbox_install_for_user: ""` makes that an int (0), so the strict
conditional check fails on the block's CHILD. Real labels both the chain's
detail record and the fatal line's `msg` with the BLOCK's `when:` value token
(`tasks/main.yml:6:9`); krikri printed the same records without the
` at '<file>:L:C'` clause at all, because the child's own forward scan for its
`when:` keyword can never reach a clause that sits above the child's name
line.

## Divergent block

```
ansible: [ERROR]: Task failed: A 'when' expression failed: Conditional result (False) was derived from value of type 'int' at '<WORK>/roles/webarchitect609.jet_brains_toolbox/tasks/main.yml:6:9'. Conditionals must have a boolean result.
krikri:  [ERROR]: Task failed: A 'when' expression failed: Conditional result (False) was derived from value of type 'int'. Conditionals must have a boolean result.
```

## Corpus fit

`expected.out` is a fresh capture of `playbook.yml` from real ansible-core
2.21.6. `roles/webarchitect609.jet_brains_toolbox/` is the role tree the round
ran (tasks, defaults and meta), so the block and its integer-producing `when:`
are the real role's YAML; only the play's inventory/host was adapted to
localhost. The role's second task needs `ansible.posix.sysctl`, which never
runs here - the first block's conditional fails before it.
