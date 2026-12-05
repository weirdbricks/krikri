# #2350 - the shortened middle link of a when: error chain keeps 2.21's clause label

- Issue: https://github.com/weirdbricks/krikri/issues/2350
- Role: `mrlesmithjr.mariadb_galera_cluster` (ubuntu host, round
  `logs___1796434681`, round29940578)
- Class: output gap - one line of the `[ERROR]` chain differed in wording

**What diverged.** The role's `tasks/main.yml:40` task

```yaml
- name: "ensure {{ mariadb_systemd_service_name }} is started on first node"
  ansible.builtin.service:
    name: "{{ mariadb_systemd_service_name }}"
    state: "started"
  become: true
  when: inventory_hostname == galera_mysql_first_node
```

gates on `galera_mysql_first_node`, whose own value does a non-empty
dict-subscript miss on a group the inventory does not define:

```yaml
galera_mysql_first_node: "{{ groups[galera_cluster_nodes_group][0] }}"
```

Real answers with the three-record chain (the middle link shortened to the
bare "Error while evaluating conditional.", the missing attribute as its own
record pinned at the defining var's value). ansible-core 2.21.6 labels
**every** stanza of that block with the failing clause, the shortened middle
link included:

```
<<< caused by >>>

A 'when' expression failed: Error while evaluating conditional.
Origin: <WORK>/playbook.yml:24:13
```

krikri printed the middle link without the label (`Error while evaluating
conditional.`), which is the 2.19 shape; only the first and third records
carried it.

**Why real labels it.** The label is not part of any one record's text - it is
the exception's own wrapper (`AnsibleError("A 'when' expression failed: %s")`)
rendered for each link of the caused-by chain, so a link whose detail real
shortens still shows it. Live-verified vs 2.21.6 via `bin/krikri-capture-case`
over this case's `playbook.yml`, and against the round's own
`cold_ansible.out`.

**Fix.** `emit_when_error_chain` (src/krikri/task_executor/
executor_vars_context.cr) now prefixes the shortened middle link with the
clause label, for all three wording classes that produce it (undefined name
reached through a var value, empty-key dict miss, non-empty dict miss).
