# 2003 - deploy_helper was an unimplemented plugin, so the fact the role installs around never existed

- Issue: https://github.com/weirdbricks/krikri/issues/2003
- Role: `mbaran0v.ansible_role_prometheus_nginxlog_exporter` (rocky host,
  round `logs___1795906053`, round29931786)
- Class: behavioural bug - task results, block count and exit code differ

**What diverged.** `tasks/install.yml`'s "initialize the deploy root and
gather facts" task calls the bare `deploy_helper:` module. Real ansible runs
it (`changed` cold, `ok` warm) and the returned `deploy_helper` fact drives
every path in the rest of the role. krikri dropped the task as an
unimplemented plugin (`skipping:`), so the very next "create release
directory" task failed argument templating with
`'deploy_helper' is undefined`, the deploy block never ran, and the run
exited 4 where real exited 0 with 13 changed tasks.

**Why.** ansible-core 2.21 no longer ships the module itself: its
`ansible_builtin_runtime.yml` redirects the bare (and
`ansible.builtin.`/`ansible.legacy.`) spellings to
`community.general.deploy_helper`. krikri had no plugin for that name, so
`MODULE_ALIASES`/`AVAILABLE_PLUGINS` resolution failed and the graceful
unavailable-module path skipped the task.

**Fixture.** The role's three deploy tasks verbatim (the two
`deploy_helper:` calls and the `file:` task between them), with
`owner`/`group`/`mode` dropped from the `file:` task so the case runs as
the local user and the deploy root pointed at the case's scratch tree.
`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 + community.general 13.2.0; `inventory.ini` pins the
interpreter on the `[local]` host.

**Fix.** `plugins/deploy_helper.cr` is the native port of
community.general's module, registered as
`community.general.deploy_helper` plus the `ansible.builtin.` spelling the
builtin runtime redirects, so the task returns the same fact, creates the
same project/releases/shared tree, and finalizes the same `current`
symlink as real instead of skipping.
