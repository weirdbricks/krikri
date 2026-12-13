# #2413 - check:veselahouba.docker_container: output differs between ansible-playbook and krikri-playbook

- Issue: https://github.com/weirdbricks/krikri/issues/2413
- Role: `veselahouba.docker_container` 1.2.0, round round29942703 (`logs___1796556913`)
- Class: check-mode behavioural bug (`Deploy container`, check phase)

**What diverged.** The role's `with_items: "{{ docker_containers }}"` over the
default `docker_containers: {}` yields ONE item, the empty dict (with_items
flattens a dict's own value, it does not iterate its keys). That item has no
`name`/`image`, so `loop_control.label: "{{ instance.name }}"` cannot template.
ansible-core 2.19 failed the ITEM there; 2.21 catches the failure in
`TaskExecutor._populate_item_label`, WARNS (Origin at the label's value token),
and falls back to the raw loop value as the item's label. krikri still failed
the item with `Failed to template loop_control.label: ...` plus the aggregate
`fatal: One or more items failed`, so it never reached the real failure: the
task's own arg finalization, reported against the LAST failing argument
(`image`) as `[ERROR]: Task failed: Finalization of task args for
'community.docker.docker_container' failed: ...`. The module never runs, so
`--check` and a real run fail identically.

**Fixture.** The role's `Deploy container` task is copied verbatim, trimmed to
that task plus the one default the loop reads (`docker_containers: {}`). The
role's apt/pip prep tasks are left out: they need a real host and this
divergence happens before any module executes.
