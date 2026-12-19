# 3107 - package:/apt: missing-name verdicts must come from the cache resolution, before apt-get

- Issue: https://github.com/weirdbricks/krikri/issues/3107
- Class: tier-2 structured output (fatal result fields) and tier-1 behaviour
  (which failure the task reports)

## What diverged

`package: {name: kpg-no-such-package-3107, state: present}` (and the same
name under `only_upgrade: true` on both dispatches) reported
`Command '/usr/bin/apt-mark manual kpg-no-such-package-3107' failed.`
(rc 100, apt-mark's own stderr) where ansible-core 2.21.6 reports
`No package matching 'kpg-no-such-package-3107' is available` - a bare
fail_json with no rc/stderr keys.

## Why

apt.py resolves every `name:` spec against the python-apt cache BEFORE it
builds an apt-get line: `package_status()` raises KeyError on an unknown
name and fails the task with "No package matching 'X' is available" right
there - ahead of install()'s `if not installed and only_upgrade: continue`
skip, so `only_upgrade: true` fails identically (live-verified vs 2.21.6),
and ahead of `mark_installed()`'s trailing `apt-mark` run, which real never
reaches for such a spec.

krikri deferred both cache-resolution verdicts to the apt-get run's own
stderr ("E: Unable to locate package"/"E: Version ... was not found", the
apt_unlocatable_name/apt_unresolvable_version_name mapping). That only
reproduces real where apt-get gets as far as its locate line: on a target
where it fails earlier - this corpus runs unprivileged, where
`apt-get install` dies on `E: Could not open lock file ... Permission
denied` - the mapping never fired, the failure fell through to
apt_install_failure_result, and its trailing apt_mark_manual_failure (a
real behavior: apt.py's mark_installed fail_json preempts install()'s own
rc!=0 data) preempted with the apt-mark message instead. `apt:` additionally
skipped the cache check entirely for `only_upgrade: true` specs.

## Fixture

`playbook.yml` pins the package:/apt: missing-name shapes, the
only_upgrade skip order on both dispatches, the first-unsatisfiable-spec
list order and install()'s "no available installation candidate for
NAME=VER" verdict (with the cache keys main() appends). `expected.out` is
`bin/krikri-capture-case`'s capture from ansible-core 2.21.6; the case
mutates nothing (every task fails in the cache resolution before any
apt-get/apt-mark run).
