# 2338 - package: a wildcard `name:` was not expanded before the installed check

- Issue: https://github.com/weirdbricks/krikri/issues/2338
- Role: `ecgalaxy.oracle_instantclient` (ubuntu), round round29940352
- Task: `Install dependencies` (tasks/setup-Debian.yml), check mode

## What diverged

The task is `package: {name: [libaio1*], state: present}`. Ansible's
`package:` action plugin delegates to apt.py on Debian hosts, and apt.py's
`install()` runs every spec through `expand_pkgspec_from_fnmatches` before
resolving anything: `libaio1*` becomes the cache's own match
(`libaio1t64` on that host), which is already installed, so install() has
an empty apt-get list and exits `changed=false`.

krikri's `package:` apt backend had no expansion at all - only its separate
`apt:` plugin did (issue #1971) - so it looked the raw pattern up as a
literal package name, `dpkg-query` had no `libaio1*` record, and the task
fell through to an `apt-get --simulate` run whose success this backend
reports as `changed`:

```
TASK [ecgalaxy.oracle_instantclient : Install dependencies] ********************
-ok: [testhost]
+changed: [testhost]
```

The PLAY RECAP followed (`changed=2` ansible, `changed=3` krikri).

## What this case pins

The issue's failing task verbatim (`become:` dropped - a localhost replay
runs as the invoking user), with `--check`. The capture host has
`libaio1t64` installed, so the glob is already satisfied and neither
engine runs apt-get: real reports `ok`, and before the fix krikri reported
`changed`.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case` (never from krikri).
