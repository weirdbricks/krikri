# #2342 - darkwizard242.terraforming: `ansible.builtin.gem` dropped as unimplemented

- Issue: https://github.com/weirdbricks/krikri/issues/2342
- Role: `darkwizard242.terraforming` (round round29940406, cold and warm)
- Class: `el-family-installing-terraforming|cold|changed`

**What diverged.** The role's EL branch installs terraforming with
`ansible.builtin.gem:`. krikri has a working `gem` plugin, but only registered
under `community.general.gem` - the FQCN ansible-core's own
`ansible_builtin_runtime.yml` redirects the legacy `ansible.builtin.gem` and
`ansible.legacy.gem` spellings onto. Name resolution only consulted
`AVAILABLE_PLUGINS` (plus a fixed collection-prefix search), so the legacy
spelling resolved to nothing, the task was reported as `uses unimplemented
plugin: ansible.builtin.gem` and shown as `skipping:` - real ansible ran it and
failed on the gem build (no ruby headers on the round's Rocky host), so the
RECAP counted `failed=1`/`skipped=2` where krikri had `failed=0`/`skipped=3`
and krikri exited 4 instead of 2.

**Same mechanism as #2341.** `PlaybookParser.resolve_module_name` now follows
the baked builtin-runtime redirect table once, through
`builtin_runtime_redirect_target`, for every `ansible.builtin.`/
`ansible.legacy.` spelling of a module that moved out of core;
darkwizard242.serverspec's `ansible.builtin.gem:` was the first call site of
that hop to be recorded (#2341's 2341-builtin-gem-redirect case) and this role
is the second, so this case exists to keep the terraforming call site pinned
through the same shared lookup rather than a per-role special case.

**Fixture.** The role's own `tasks/main.yml`, `defaults/main.yml` and
`install_debian.yml` are verbatim; `ansible_os_family=RedHat` is pinned in the
inventory so the round's EL branch is the one that runs (a case cannot gather
facts off a real host). `tasks/install_el.yml` is trimmed to the failing gem
task - the two `package:` tasks the role runs above it install epel-release
and ruby on the target, which a corpus case may not do - and its
`executable:` is pinned at a nonexistent path: the round's failure was a gem
native-extension build on a Ruby-installed Rocky host, which cannot be
reproduced in-process, while a missing executable fails the same task
identically on both engines (real's gem.py runs `<gem> --version` through
`get_rubygems_version` first). What the case pins is that the task is DISPATCHED
to the gem module at all, instead of being dropped and skipped.
