# #3619 - ansible.posix collection data pinned at 2.1.0 emits spurious module_utils deprecations

- Issue: https://github.com/weirdbricks/krikri/issues/3619
- Module: `ansible.posix.synchronize` (unpinned)
- Class: output gap (spurious deprecation warnings)

krikri's baked collection runtime data captured ansible.posix 2.1.0, while the
installed ansible.posix on the parity target is 2.2.2. 2.2.x migrated the
synchronize action plugin and module payload off the deprecated
`ansible.module_utils._text` and `_collections_compat` imports, so real
ansible-core 2.21.6 emits no `[DEPRECATION WARNING]` lines and registers no
`deprecations` entries for an unpinned task. krikri emitted the 2.1.0 pair of
action-plugin imports (to_text + _collections_compat) and payload imports
(to_bytes + to_native).

This case runs a plain localhost synchronize and reports the registered
deprecations count (expected `0`) with no deprecation block on stderr.
`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
