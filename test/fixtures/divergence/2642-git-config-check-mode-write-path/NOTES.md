# #2642 - git_config's check-mode write path

- Issue: https://github.com/weirdbricks/krikri/issues/2642
- Module: `community.general.git_config` (12.5.0)
- Class: output gap (registered result's `msg` text and its diff's `before` list)

## What diverged

1. The check-mode write path reported `msg: "setting changed (check mode)"`.
   Real's check-mode branch only skips the `run_command`; the `exit_json`
   under it still passes `msg='setting changed'`, so a `--check` run reports
   the same words as a real write. Nothing else in real's output ever says
   "(check mode)".
2. A config value with an embedded newline is printed by `git config
   --get-all` as several lines, one of them empty, and real's
   `out.rstrip().splitlines()` keeps that empty entry as a value of its own.
   krikri's `reject(&.empty?)` dropped it, so the diff's `before` list came
   back one element shorter (`["a", "b"]` for real's `["a", "", "b"]`).

## Fixture

`multi.conf.seed` is that stored value's on-disk form (git escapes it to
`a\n\nb`); the case copies it to `multi.conf` with `check_mode: false` under
`--check`, so both the seed and the task's pending write are pinned. The
`new.conf` task never writes anything (check mode), so it needs no seed.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.

## Why the kpg row pointed here and not at git_config

The kpg-playbook discovery row that opened this issue
(`000034-multi-git_config-chaos.yml`, signature
`check-mode:d1557ebab536`) is the generator's check-mode oracle flagging a
mutation BOTH engines make: that playbook's `kernel_blacklist` task creates
`/etc/modprobe.d/blacklist-ansible.conf` in check mode on real and on krikri
alike (its own documented limit, `KNOWN_MISSING.md`, issue #1860). The
git_config task in the same playbook fails argument validation
(`ViolateConstraint on t0:required_if:scope`) and never touches git, and its
stdout comparison row is `divergent=false`. The two gaps above were found by
diffing the module's whole argument surface against real ansible instead.
