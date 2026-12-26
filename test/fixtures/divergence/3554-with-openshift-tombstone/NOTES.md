# #3554 - with_openshift: tombstone should refuse the run at load

- Issue: https://github.com/weirdbricks/krikri/issues/3554
- Task: `debug` with `with_openshift: [x]`
- Class: behaviour (load-time loop keyword resolution / removed plugin)

**What diverged.** A `with_<lookup>:` keyword naming a tombstoned lookup
plugin asks real's lookup loader for membership during Task.preprocess_data,
which raises `AnsiblePluginRemovedError` before any PLAY banner: rc=1 and a
bare `[ERROR]: The 'kubernetes.core.openshift' lookup plugin has been
removed. ...` line on stderr. krikri refused `with_openshift` as an invalid
task attribute (rc=4) because the tombstone was not captured.

**Fixture.** Minimal `with_openshift:` repro with the pinned kubernetes.core
6.1.0 collection metadata in `envcoll/`. `expected.out` (stderr only) and
`exit_code.txt` were captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
