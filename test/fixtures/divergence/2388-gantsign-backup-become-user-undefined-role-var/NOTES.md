# #2388 - gantsign.backup: become_user: chain blamed an unrelated role var

- Issue: https://github.com/weirdbricks/krikri/issues/2388
- Role: `gantsign.backup` (ubuntu, round `round29942054`)
- Class: output gap (the failing task's [ERROR] chain)

## What diverged

The role ships no `backup_user` default at all, while its `vars/main.yml`
declares `backup_group: '{{ backup_user }}'`. The task

```yaml
- name: create backup script directory
  become: yes
  become_user: '{{ backup_user }}'
```

therefore reaches an undefined name directly from the keyword's own template.
Real ansible-core 2.21.6 folds the bare message into the middle link and stops
there:

```
Error processing keyword 'become_user': 'backup_user' is undefined
Origin: <WORK>/roles/gantsign.backup/tasks/main.yml:4:16
```

krikri printed a three-link chain whose innermost cause pointed at
`vars/main.yml:3`:

```
Error processing keyword 'become_user'.
...
<<< caused by >>>

'backup_user' is undefined
Origin: <WORK>/roles/gantsign.backup/vars/main.yml:3:15
```

## Why

The keyword-failure chain scan (`keyword_failure_json` in the executor) asked
for a var-layer definition whose own value strictly fails with the same
message, without telling it which vars the keyword's template can reach.
`backup_group` is such a definition but the `become_user:` template never
reads it, so the scan claimed a definition real never names. The scan now gets
the keyword's own source text as its reachability seed (the same
`reachable_from` filter the arg-value chain scans already use), so only a
definition the keyword template actually reaches - `become_user: "{{ x }}"`
behind `x: "{{ missing }}"`, issue #209's shape - keeps the three-link chain.

## What this case pins

The role's `tasks/main.yml` failing task and its `vars/main.yml` verbatim,
reached through a play that runs the role with `become: true`. The rsync
install task that precedes it is dropped because it needs a real host and has
no part in the failure. `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6.
