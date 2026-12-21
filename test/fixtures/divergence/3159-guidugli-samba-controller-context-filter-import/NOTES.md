# #3159 - guidugli.samba: Skipping plugin / controller-context import deprecation order

- Issue: https://github.com/weirdbricks/krikri/issues/3159
- Role: guidugli.samba (round round29964480, logs___1797868140)
- Task: `Check SELinux boolean values` (assert.yml:61, `vars[item] | type_debug`)
- Class: output gap - warning/deprecation ordering and leaked Display hint

## Divergence

The role's `filter_plugins/nt_hash.py` imports `ansible.errors` before the
deprecated `ansible.module_utils._text.to_bytes`, so the `to_bytes`
deprecation fires through ansible's Display directly in controller context
(straight to the wrapper's stderr) before the later `from Crypto.Hash import
MD4` fails the plugin import.

Real ansible prints the load warning first and the deprecations second:

    [WARNING]: Skipping plugin (...), cannot load: ...
    [WARNING]: Deprecation warnings can be disabled ...
    [DEPRECATION WARNING]: Importing 'to_bytes' ...

krikri replayed the stderr deprecation before printing the skip warning,
and kept the Display hint line that came with it as "WorkerProcess ...
errantly sent data directly to stderr" noise:

    [WARNING]: Deprecation warnings can be disabled ...
    [DEPRECATION WARNING]: Importing 'to_bytes' ...
    [WARNING]: Skipping plugin (...), cannot load: ...
    [WARNING]: WorkerProcess for [...] errantly sent data directly to stderr ...
        [WARNING]: Deprecation warnings can be disabled ...

## Fix

The skip warning now goes through one shared `PluginLoadWarning` emitter
(used by the filter, test, callback and vars loaders), and the wrapper's
controller-context stderr deprecations are buffered with the load's other
deprecations so skip warnings always print first. Display's one-time hint
line is no longer mistaken for direct plugin stderr noise.

## Corpus fit

`playbook.yml` runs the role's validation include chain (the failing task is
the real `assert.yml` verbatim) against localhost. `nt_hash.py` keeps the
real import order and uses `import toml` as the failing import instead of
`Crypto`: toml is absent on every controller the suite runs on, while
pycryptodome's presence varies, and the mechanism (controller-context
deprecation + unloadable file) is identical. `expected.out` was captured
from pinned ansible-core 2.21.6 by `bin/krikri-capture-case`.
