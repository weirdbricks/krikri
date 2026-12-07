# cloudtooling.springboot: Copy dist archive

- issue: #2423
- role: cloudtooling.springboot (v2.0.0, from galaxy)
- round: round29943874
- phase: cold and warm (block 9)
- task: Copy dist archive
- divergence: bytes differ (397 B ansible, 377 B krikri)
- round versions: krikri 0.9.3537 (debug), ansible-playbook [core 2.21.6]

The role's own `defaults/main.yml` leaves `springboot_dist_file:` as YAML
null, so the task's whole-span `src: "{{ springboot_dist_file }}"` renders to
Python None. unarchive's action plugin checks `source is None or dest is
None` before the module runs and fails with its own action-level
"src (or content) and dest are required"; krikri's action-level check was a
key-presence one, so the task fell through to the module, which reported a
missing source as "Source '' failed to transfer".

## Divergent block

```
ansible: [ERROR]: Task failed: src (or content) and dest are required
         fatal: [testhost]: FAILED! => {"changed": false, "msg": "src (or content) and dest are required"}
krikri:  [ERROR]: Task failed: Source '' failed to transfer
         fatal: [testhost]: FAILED! => {"changed": false, "msg": "Source '' failed to transfer"}
```

## Corpus fit

`expected.out` is a fresh capture of `playbook.yml` from real ansible-core
2.21.6. The role ships its real `defaults/main.yml` (so the null default is
the role's, not the case's) and only the failing task from its task file -
the tasks before it create a group, a user and a deploy folder, which this
case must not do on the host.
