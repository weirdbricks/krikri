# #3013 - dnf fatal GPG signature-check failure falls through to the raw stderr dump

- Issue: https://github.com/weirdbricks/krikri/issues/3013
- Role: `mina-alber.wireguard-ansible` (round `logs___1797510577`, Rocky 9)
- Task: `package: name: "{{ item }}" state: latest` over the role's
  `wireguard-dkms` / `wireguard-tools` loop, where rpm refuses the EL7 repo's
  SHA1 signatures.

**What diverged.** Ansible's dnf module checks the downloaded package itself:
when libdnf's `_sig_check_pkg` returns a fatal status (not 0/1), the module
raises `Failed to validate GPG signature for <nevra>: Problem opening package
<file>.rpm`, where the nevra carries the package's epoch. The CLI only prints
the rpm warning/`Problem opening package` lines (with the file name, which
omits the epoch), so krikri's GPG classifier did not match and fell through to
`Failed to install <name>: <stderr>` with a stderr payload and no rc/results.

**Fixture.** `fakelibs/dnf` is a minimal python-dnf stand-in whose
`Base._sig_check_pkg` returns the fatal `(2, "Problem opening package ...")`
status with the epoch-carrying package name, so real ansible's embedded dnf
module reproduces the issue message. `fakebin/dnf`/`yum` give krikri's CLI path
the same transaction table (epoch column included) and stderr warnings/error
duplicated by the `dnf ... || yum ...` compound. The local spec host has no
dnf, so the task pins `use: dnf` while keeping the issue's `package:` task
shape. `expected.out` was captured from real ansible-core 2.21.6 via
`bin/krikri-capture-case`.

**Fix.** `DnfInstallFailures#fatal_gpg_check_msg` recognizes rpm's
`Problem opening package <file>.rpm` line, recovers the epoch-carrying nevra
from the transaction table row matching the file stem, and reports ansible's
bare GPG-validation failure shape (`changed`/`msg`/`rc`/`results`, no stderr
or failures key).
