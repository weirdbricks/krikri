# 2336 - gwerlas.system: a zero-item loop task warns and deprecates where real does not

- Issue: https://github.com/weirdbricks/krikri/issues/2336
- Role: `gwerlas.system` (ubuntu), round `logs___1796415959`, round29940266

## What diverged

The round's cold and warm transcripts were identical up to the trailer, where
krikri printed three extra `[DEPRECATION WARNING]` lines and one extra
`[WARNING]` block after the PLAY RECAP:

```
[DEPRECATION WARNING]: The `ansible.module_utils.common._collections_compat` module is deprecated. ...
[DEPRECATION WARNING]: Importing 'to_text' from 'ansible.module_utils._text' is deprecated. ...
[WARNING]: The loop variable 'item' is already in use.
Origin: <unknown>
...
```

Both belong to one task: `tasks/package-managers/apt/configure.yml`'s
`APT - Configure - Sources list`, which sits inside the role's
`include_tasks: "{{ role_path }}/tasks/{{ item }}.yml"` loop (so the include's
`item` is in the included task's variables) and whose `with_subelements:` over
an empty `system_apt_sources_list` binds no item at all. Real prints one bare
`skipping:` for it and nothing else: `_execute` only hands `_run_loop` a loop
whose item list is non-empty, so `_check_loop_control` never runs, and a task
real never enters never templates its `vars:` - which is where the
`ansible.utils.remove_keys` chain lives, the chain that makes ansible-core's
loader import the whole `ansible.utils` plugins/filter package (whose files
still import the deprecated `ansible.module_utils` paths).

## Fix

Two things real couples to "the loop binds an item":

- `TaskExecutor#warn_loop_var_collision` now takes the item count and stays
  silent for zero items, and warns with 2.21.6's wording (`The variable
  '<name>' is already in use.`, not the 2.19-era `The loop variable ...`).
- A collection's `plugins/filter` import block is no longer queued for "the
  next filter-bearing compile" (that queue is for the role
  `filter_plugins/*.py` kind, which real re-imports at every filter-bearing
  compile): every compile that would print a collection's block derives it
  from that compile's own filter names, so holding one for an unrelated later
  compile invented output real never printed. Real printed those lines here
  only because the role's own later template compiles followed.

## Case

The role's `tasks/main.yml` include loop and the failing apt-sources task
copied verbatim, with the `ansible.builtin.lineinfile` `path:` redirected to
the case's own directory (the case tree must not write `/etc/apt`), its
`become: true` and `notify:` dropped (the round ran as root; the handler never
fires for a zero-item loop), and the `system_apt_sources_list: []` default the
Ubuntu host of the round resolves. The trailing template task is the role's own
next template compile (`tasks/package-managers/apt/unattended-upgrades.yml`,
verbatim template) - the compile at which the deferred block used to surface.
