# 2472 - wayofdev.dock's community.general.homebrew install task

Issue: https://github.com/weirdbricks/krikri/issues/2472 (round 1796798781,
`wayofdev.dock`, ubuntu, krikri 0.9.3567).

## What diverged

`tasks/main.yml` include_tasks `install.yml`, whose third task is an ungated
`community.general.homebrew:` install of the dockutil tap (it is `when:
dockutil_not_found`, and the preceding `command: dockutil -V` probe always
misses on a Linux host, so the condition is true). Real ansible resolves the
FQCN to the collection's module and RUNS it, so the module's
`get_bin_path("brew", required=True)` fails the task and drops the host:

```
[ERROR]: Task failed: Module failed: Failed to find required executable "brew" in paths: ...
fatal: [localhost]: FAILED! => {"changed": false, "msg": "Failed to find required executable \"brew\" in paths: ..."}
```

krikri had no `community.general.homebrew` entry, so the task took the
graceful unavailable-module skip (`skipping:`, engine-limit exit 4) and the
play carried on into `remove.yml`, failing there on the missing dockutil
binary instead - `ok=12 failed=1 skipped=10` against real's
`ok=11 failed=1 skipped=9`.

## Fix

`plugins/homebrew.cr` already ports the module (and its brew lookup); the
`community.general.` FQCN is now registered alongside the `ansible.builtin.`
spelling that ansible-core's own runtime redirect resolves (same shape as
`community.general.osx_defaults`, issue #2238). The brew search itself moved
to `PluginHelpers::GetBinPath`, so this call site, homebrew_cask, osx_defaults
and every `find_required_binary` user share one port of basic.py's
get_bin_path.

Only the pre-brew-lookup surface is ported: everything behind a successful
lookup needs a real macOS/linuxbrew host (KNOWN_MISSING.md).
