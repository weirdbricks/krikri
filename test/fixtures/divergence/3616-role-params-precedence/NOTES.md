# #3616 - role top-level params and meta dependency params precedence tier

- Issue: https://github.com/weirdbricks/krikri/issues/3616
- Task: a `roles:` entry's top-level params (`- role: r, key: value`) and
  meta/main.yml dependency params must sit at Ansible's "role params" tier:
  above register/set_fact/include_vars/task vars/role vars and below include
  params/extra vars/magic vars. They must survive through include_tasks and
  block propagation inside the role.

**What diverged.** RoleLoader merged a role entry's `vars:` mapping and its
top-level params into the role-vars tier (and meta dependency params arrived
there too), so a register/set_fact/include_vars/task var shadowed them.
`Task#role_params` now carries the effective chain params separately and
build_vars_context/delegated_base_vars_for apply them after include_vars/
set_fact/register and before include params/extra/magic. The invocation params
remain in role_vars for origins/propagation compatibility but are overridden
at the role-params tier.
