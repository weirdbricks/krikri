# #2417 - ansibleguy.sw_awx: the role-not-found list lost the role's own collections prefix

- Issue: https://github.com/weirdbricks/krikri/issues/2417
- Role: `ansibleguy.sw_awx` (ubuntu), round `round29942801`
- Evidence: `logs___1796565585/ansibleguy_sw_awx/compare_cold.diff`
- Class: output gap (a missing prefix in the [ERROR] block, 33 bytes short)

## What diverged

The role's `meta/main.yml` declares

```yaml
collections:
  - 'community.general'
```

and its `tasks/main.yml` statically imports `ansibleguy.infra_docker_minimal`,
a role the round never installed. The play itself declares no `collections:`,
so real ansible's message prefixes the search-path list with
`community.general:ansible.legacy:` while krikri started straight at the
role paths.

ansible-core 2.21.6 resets each role's collection list to the role's OWN
meta/main.yml declaration (`Role._load_role_data`: "roles do not inherit
collections from parents"), appends `ansible.legacy` when the list is
non-empty, and `RoleDefinition._load_role_path` builds the message from
`self._collection_list + role_search_paths`. The importing TASK's collection
scope is therefore the role's list - its meta collections - whether the import
is a static `import_role:` or a runtime `include_role:`.

krikri's parse-time static import_role check (and its runtime include_role
scope) used `play.role_meta_collections || play.collections`, which is nil for a
role that declares none: a meta-less role's tasks then wrongly inherited the
play's `collections:`, the mirror-image bug. Both call sites now share
`PlaybookParser.role_task_collections`, and `RoleLoader.load_tasks_file` marks
a meta-less role with an empty list so nil keeps meaning "not inside a role".

## Case

`playbook.yml` is the round's own `roles: [ansibleguy.sw_awx]` play adapted to
localhost; `roles/ansibleguy.sw_awx/` is verbatim from the round's
`work/roles/` (the trimmed tasks file keeps the failing task on its original
line 5, so the Origin line matches). The failure happens while the role is
parsed, so nothing runs on the host. `expected.out` is
`bin/krikri-capture-case`'s capture from ansible-core 2.21.6.
