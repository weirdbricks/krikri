# #2360 - uchida.nvidia-container-runtime: a skipped loop item's deprecation

- Issue: https://github.com/weirdbricks/krikri/issues/2360
- Role: `uchida.nvidia-container-runtime` (rocky, round `logs___1796473646`)
- Class: missing output (the `deprecations` entry in a registered loop item's
  skip dict)

## What diverged

The role's `tasks/main.yml` imports `debian.yml` under
`when: ansible_os_family == "Debian"`, so on the Rocky host every task in that
file is skipped per item. The last two are:

```yaml
- name: nvidia-container-runtime apt repositories are registered
  apt_repository:
    ...
  with_items:
    - 'deb https://nvidia.github.io/libnvidia-container/...'
    - 'deb https://nvidia.github.io/nvidia-container-runtime/...'
  register: nvidia_container_runtime_apt_repo

- name: set fact for apt repository already exists or not
  set_fact:
    nvidia_container_runtime_apt_repo_exists: "..."
  with_items: "{{ nvidia_container_runtime_apt_repo.results }}"
```

Real ansible-core 2.21.6 runs every loop iteration inside its own
`DeferredWarningContext`, so the `ansible_os_family` read the item's skipped
`when:` made rides THAT item's result: each of the first loop's registered
`results` is `{changed, failed, skipped, deprecations, skip_reason,
false_condition, ansible_loop_var, item}`. The second loop iterates those
dicts, so its `item=` line printed the whole dict, `deprecations` included
(1234 bytes per line). krikri's per-item skip dict carried no `deprecations`
(700 bytes), so the transcript differed.

## Why

`loop_item_skip_result` builds every skipped item's registered dict from the
item's label and failing clause only. The per-item deprecation entries were
already collected - the loop pass opens one capture window and marks its size
per iteration (issue #1668's machinery) - but only EXECUTED items had their
range read back out; a skipped item's `next` left its range unrecorded, and
`SkippedLoopItem` had no place to carry the entries to the point where the
dict is built.

## What this case pins

The role's diverging task verbatim, looping over an all-skipped loop's
registered results, with the two `item=` dicts carrying the
`INJECT_FACTS_AS_VARS` entry between `skipped` and `skip_reason`, the single
deprecation block for the shared clause, and the recap.

Two adaptations, both noted here: the loop above it is the role's
`apt_repository:` one with a `debug:` payload (the real one rewrites
`/etc/apt/sources.list.d`, and its per-item skip dicts are identical - the
registered results the diverging task iterates are the same shape either
way), and the clause is spelled `== "RedHat"` because the corpus runs on a
Debian-family controller, where the role's own `== "Debian"` would not skip.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
