# #3562 - hashi_vault lookup with its collection not installed

- Issue: https://github.com/weirdbricks/krikri/issues/3562
- Task: `set_fact` whose value calls `lookup('hashi_vault', secret='x')`
- Class: tier 1 behaviour (missing lookup plugin)

**What diverged.** On a controller without community.hashi_vault and without
`hvac`, real ansible fails with "The lookup plugin 'hashi_vault' was not
found."; krikri reported the missing `hvac` instead. krikri also ignored
`ANSIBLE_COLLECTIONS_SCAN_SYS_PATH=false`, so it kept finding collections
installed in python packages that real no longer searched.

**Fixture.** `env.txt` hides every installed collection, so the replay does not
depend on the host. `expected.out` was captured from real ansible-core 2.21.6
with `bin/krikri-capture-case`. The installed-collection half (issue #436) names
the controller's host in its message, so it is pinned in
`test/integration/version_test_plugin_failure_test.cr` instead.
