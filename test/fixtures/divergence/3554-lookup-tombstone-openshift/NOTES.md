# #3554 - lookup tombstone (openshift) reported as not found

- Issue: https://github.com/weirdbricks/krikri/issues/3554
- Task: `set_fact` whose value calls `lookup('openshift', 'x')`
- Class: tier 1 behaviour (removed lookup plugin routing metadata)

**What diverged.** Lookup plugin tombstones were not captured in krikri's
collection runtime data (only redirects were), so `openshift` -> the
kubernetes.core 6.1.0 `plugin_routing.lookup.openshift` tombstone had no
removal event. Real's lookup loader raises `AnsiblePluginRemovedError` with
the rendered removal message at load time ("The lookup plugin 'openshift'
failed to load: The 'kubernetes.core.openshift' lookup plugin has been
removed. ... This feature was removed from collection 'kubernetes.core'
version 0.1.0."). krikri said "The lookup plugin 'openshift' was not found."

**Fixture.** Minimal lookup call with the pinned kubernetes.core 6.1.0
collection metadata in `envcoll/`. `expected.out` and `exit_code.txt` were
captured from real ansible-core 2.21.6 with `bin/krikri-capture-case`.
