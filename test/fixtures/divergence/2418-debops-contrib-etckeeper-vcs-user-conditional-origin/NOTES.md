# debops-contrib.etckeeper: Set user, email for the git repository

- issue: #2418
- role: debops-contrib.etckeeper (master, from galaxy)
- round: round29942829
- phase: cold and warm (block 14)
- task: Set user, email for the git repository
- divergence: bytes differ (2137 B ansible, 2121 B krikri)
- round versions: krikri 0.9.3530 (debug), ansible-playbook [core 2.21.6]

The task's `when:` is a parenthesized and-chain whose second operand is a
`default`-pass-through variable, and the role's own defaults make that
variable an empty string - a non-boolean result. ansible's data lineage
reports the value's DEFINING site; krikri reported the `when:` token, because
the chain walk saw the chain's outer parens on its first/last operand and did
not recognise a `NAME | d()` operand as carrying a variable at all.

## Divergent block

```
ansible: ... Conditional result (False) was derived from value of type 'str' at '<WORK>/roles/debops-contrib.etckeeper/defaults/main.yml:98:22'. Conditionals must have a boolean result.
krikri:  ... Conditional result (False) was derived from value of type 'str' at '<WORK>/roles/debops-contrib.etckeeper/tasks/main.yml:95:9'. Conditionals must have a boolean result.
```

## Corpus fit

`expected.out` is a fresh capture of `playbook.yml` from real ansible-core
2.21.6. The role ships its real `defaults/main.yml` (so `etckeeper__vcs_user:
''` keeps line 98, column 22) and only the failing task from `tasks/main.yml`
- the conditional fails before `ini_file` could write to `/etc`, and the
role's other tasks need a real host.
