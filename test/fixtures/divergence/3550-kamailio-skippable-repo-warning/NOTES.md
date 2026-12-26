# #3550 - skippable dnf repo's metadata warning reported as the fatal msg

- Issue: https://github.com/weirdbricks/krikri/issues/3550
- Role: khorsmann.kamailio (rocky), round round29970690
- Task: `Ensure kamailio is installed.` (tasks/setup-RedHat.yml:24,
  `package: name: kamailio state: present`)
- Class: output gap - the fatal msg is the skipped repo's metadata warning
  instead of ansible's per-spec install failure.

**What diverged.** The role's `kamailio-5.4.0` repo sets
`skip_if_unavailable=True` and its `repomd.xml` cannot download on Rocky 9.
Ansible's dnf module calls `fill_sack()`, which logs the repo's RepoError as
a warning, lists the repo in `Ignoring repositories: kamailio-5.4.0`,
disables it and goes on to mark `kamailio` missing - so real reports the
per-spec shape `msg: Failed to install some of the specified packages`,
`failures: ["No package kamailio available."]`, `rc: 1`, `results: []`.
krikri's shared `DnfInstallFailures.repo_metadata_failure_msg` treated the
first metadata error line in dnf's CLI output as fatal, masking the
missing-package failures list and reporting the bare metadata msg.

**Fix.** `repo_metadata_failure_msg` now reads dnf's `Ignoring repositories:`
warning and skips metadata errors for repos dnf ignored; when a
non-skippable repo aborts `fill_sack` after earlier skip warnings (no
Ignoring line is then printed) the last metadata error line is the fatal
one. Every emitter of this verdict already routes through that helper.

**Fixture.** `fakebin/dnf`/`yum`/`rpm` give krikri the dnf 4.14 CLI
output for that repo/package state (captured live on Ubuntu 24.04's
dnf 4.14.0, the same release Rocky 9 ships), while `fakelibs/dnf` is a
minimal python-dnf stand-in letting real ansible-core 2.21.6 run the same
task on the Debian spec host; `use: dnf` pins the backend (the role's
Rocky target picks dnf from `ansible_pkg_mgr`) and the role's
`kamailio_package_name` default is inlined. `expected.out` was captured
from real ansible-core 2.21.6 via `bin/krikri-capture-case`.
