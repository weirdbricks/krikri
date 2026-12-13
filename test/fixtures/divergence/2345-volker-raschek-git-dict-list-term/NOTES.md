# 2345 - volker-raschek.git: the dict lookup names its refused list term's lazy class

- Issue: https://github.com/weirdbricks/krikri/issues/2345
- Role: `volker-raschek.git` (rocky), round `logs___1796423394`

## What diverged

The role's `tasks/main.yaml` has

```yaml
- name: Configure git
  ansible.builtin.include_tasks: git_user.yaml
  with_dict:
  - "{{ git_users }}"
```

with `git_users: []` from the role's own defaults. The explicit YAML list is
the dict lookup's ONE term, and lookup/dict.py refuses a non-Mapping term. Real
names the class of the templated term - ansible's lazy template container -
where krikri printed the plain `list`:

```
- got '[]' of type <class 'ansible._internal._templating._lazy_containers._AnsibleLazyTemplateList'>)
+ got '[]' of type <class 'list'>)
```

## Fix

Every `with_dict:` refusal of a non-Mapping term now goes through one builder,
`dict_lookup_type_error` in `src/krikri/task_executor/executor_loops.cr`, which
owns the wording and the class name ansible's templar tags the term with
(`dict_term_type_name`). The same funnel also fixed two neighbouring routes:

- a filter-chain source resolving to a scalar printed the `Task failed:`-
  prefixed conditional chain where real prints the lookup's own bodyless
  `Origin: <unknown>` / `invoke_lookup()` block;
- an array-wrapped templated SCALAR source bound no loop item at all, so the
  task ran once and died on `'item' is undefined`.

## Case

The role's "Configure git" task verbatim (with its `git_user.yaml`), plus the
empty `git_users` default. The loop term is refused before the include is ever
entered, so the included file is never read.
