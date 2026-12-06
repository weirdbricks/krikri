# singleplatform-eng.users: `Creating groups` loop source is an Omit scalar

- issue: https://github.com/weirdbricks/krikri/issues/2402
- role: orachide.springboot_service (round `logs___1796547306/orachide_springboot_service`)
  via its dependency `singleplatform-eng.users`
- phase: cold + warm (`ansible-playbook` vs `krikri-playbook`)
- task: `Creating groups`, `roles/singleplatform-eng.users/tasks/main.yml:4` -
  the role's first task, `with_items: "{{groups_to_create}}"`
- divergence: krikri iterated the omit sentinel as ONE loop item, so the
  `ansible.builtin.group` task then failed on `{{ item.name }}` and printed
  the whole "Task failed: Finalization of task args ... object of type 'str'
  has no attribute 'name'" chain (`(item=__crystal_ansible_omit__)`) where
  real fails the task at loop-source resolution with a bare
  `[ERROR]: A template was resolved to an Omit scalar.` block.

## What diverged

orachide.springboot_service's `meta/main.yml` passes its dependency
`groups_to_create: "{{ sb_user_groups_definitions | default(omit) }}"`, and
the variable is undefined by default, so the value is Ansible's `omit`
singleton. Ansible strips omit only during module-arg finalization; anywhere
else the template result stays the singleton and the templar reports it
(`AnsibleValueOmittedError`). Resolving the loop source is one of those places,
so real fails the task there - keyword finalization, before any `when:` or
per-item render - with the Origin pinned at the `with_items:` value token and
the `AnsibleValueOmittedError` help text as the block's tail.

krikri's loop-source resolution had the whole-source omit check only on the
filter-chain path (and raised it into the when:-evaluation chain, adding a
"Task failed:" prefix and a task-name Origin), while the DIRECT
`with_items: "{{ groups_to_create }}"` path had no check at all and
scalar-wrapped the sentinel into one loop item.

## Fix

`LoopOmitError` (a `LoopTypeError` subclass, so it rides the existing
keyword-finalization channel: bare registered msg, origin at the loop value
token, module-keyed `changed: false` dump, never when:-shielded) raised from
both resolution paths, with `AnsibleValueOmittedError`'s help text as the
block's tail line. An ARRAY-WRAPPED source (`with_items: ["{{ var }}"]`) still
templates its elements individually, so an omit element is obliterated and the
loop iterates nothing (task skipped), matching real.

## Case

`playbook.yml` runs the role verbatim from `roles/` (the Galaxy install's
`tasks/main.yml` and `defaults/main.yml`, byte-identical) with only the one
param the real dependency sets, so real's Origin block is the role's own
`tasks/main.yml:4:15` as in the round. `expected.out` was captured from real
ansible-core 2.21.6 with `bin/krikri-capture-case` (exit 2), and
`inventory.ini` pins the interpreter on the `[local]` host.
