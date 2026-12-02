# 2238 - ayltai.macos_preferences osx_defaults under --check

Issue: https://github.com/weirdbricks/krikri/issues/2238 (round 1796226765,
`ayltai.macos_setup`, rocky, krikri 0.9.3391).

## What diverged

`tasks/settings.yml` opens with `changes Launchpad grid columns`, an
`osx_defaults:` task with no `when:` guard (the role is macOS-only but nothing
gates the task on the platform). Ansible resolves the bare name through
ansible-core's own runtime redirect to `community.general.osx_defaults` and
runs it, so on the Linux testhost the module's constructor fails at once and
drops the host:

```
[ERROR]: Task failed: Module failed: Unable to locate defaults executable.
```

krikri had no plugin for the module, so the task took the graceful
unavailable-module skip (`skipping:`, engine-limit exit 4) and the play ran
the other ~60 settings tasks - 63 blocks against real's 9.

## Fix

`plugins/osx_defaults.cr` ports the module's argument validation and the
`get_bin_path("defaults")` (then `plutil` for `type=dict`) probe its
constructor runs before any state's work, check mode included. Everything
behind a successful probe needs a real macOS host and is deliberately
unported (KNOWN_MISSING.md).
