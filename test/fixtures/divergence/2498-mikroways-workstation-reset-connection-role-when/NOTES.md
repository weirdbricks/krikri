# #2498 - mikroways.workstation: a role-gated `meta: reset_connection` inside an included file

- Issue: https://github.com/weirdbricks/krikri/issues/2498
- Role: `mikroways.workstation` (ubuntu), round29947398
- Class: output gap - a missing warning line.

## What diverged

`mikroways.workstation` imports `geerlingguy.docker` with its own `when:`:

```yaml
- name: Install docker
  ansible.builtin.import_role:
    name: geerlingguy.docker
  when: workstation_docker_enabled and ansible_facts['os_family'] | lower != "archlinux"
```

The role then `include_tasks:` its `docker-users.yml` (gated on
`at_least_one_user_to_modify is defined`), whose last task is

```yaml
- name: Reset ssh connection to apply user changes.
  meta: reset_connection
```

Real ansible printed `[WARNING]: reset_connection task does not support when
conditional` after the recap; krikri printed nothing.

## Why

`_execute_meta` warns whenever `task.when` is truthy. For a `meta:` action
that is never the include statement's own `when:` (ansible's dynamically
loaded blocks skip their statement as a parent), but every `when:` ABOVE that
statement still rides the parent chain: a `block:`, a role entry, an
`import_tasks:`/`import_role:` line. krikri merged a static import's or role
entry's clause into the loaded task's `when_condition` only, so a nested
dynamic include's children saw no `when:` at all.

## The fix

`PlaybookParser.record_parent_chain_when` records the clause as the task's
parent-chain `when:` (`Task#block_inherited_when`, the field the existing
dynamic-include child propagation already carries), called from the three
static `when:` merge sites: the parser's `import_tasks:` splice, the
executor's `import_role:` splice, and `RoleLoader.apply_role_when` for
`roles:` entries and dependencies.

Live-verified vs ansible-core 2.21.6 on this box (`localhost`): the warning
appears for the `import_role:`, `import_tasks:` and `roles:` entry shapes, and
does NOT appear when the include statement alone carries the `when:`.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6. The role's `user:` task above the meta is not shipped: it
only mutates the host and is not part of the divergence.
