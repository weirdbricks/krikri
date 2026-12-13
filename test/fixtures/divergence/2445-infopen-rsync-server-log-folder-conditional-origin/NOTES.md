# infOpen.rsync-server: CONFIG | Ensure log folder exists

- issue: #2445
- role: infOpen.rsync-server (0.4.0, from galaxy)
- round: round29944492
- phase: cold and warm (block 17)
- task: CONFIG | Ensure log folder exists
- divergence: bytes differ (1501 B ansible, 1492 B krikri)
- round versions: krikri 0.9.3552 (debug), ansible-playbook [core 2.21.6]

The task's `when:` tests a LEAF of a container whose value arrives through two
layers: the role's own default is only the single-variable template
`rsync_server_paths: "{{ _rsync_server_paths }}"`, and the dict itself is
loaded from `vars/os_family/debian.yml` by the role's `include_vars:`. ansible's
data lineage tags the leaf with the position the container was finally rendered
FROM, so real names the `path:` value inside the included vars file; krikri
named the `when:` token instead, because its dotted-path origin lookup read the
role default's own file and found no such leaf there.

## Divergent block

```
ansible: ... Conditional result (True) was derived from value of type 'str' at '<WORK>/roles/infOpen.rsync-server/vars/os_family/debian.yml:11:13'. Conditionals must have a boolean result.
krikri:  ... Conditional result (True) was derived from value of type 'str' at '<WORK>/roles/infOpen.rsync-server/tasks/manage_config.yml:50:9'. Conditionals must have a boolean result.
```

## Corpus fit

`expected.out` is a fresh capture of `playbook.yml` from real ansible-core
2.21.6. The role's `defaults/main.yml` and `vars/os_family/debian.yml` are
shipped verbatim (so the inner dict's `path:` keeps line 11, column 13) along
with only the failing task from `tasks/manage_config.yml` - the conditional
fails before `file:` could touch `/var/log`, and the role's other tasks need a
real host.
