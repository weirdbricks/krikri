# #3026 - dnf fatal GPG check on a repo package loses the epoch-carrying nevra

- Issue: https://github.com/weirdbricks/krikri/issues/3026
- Found by: source-level audit of the package-manager GPG-error formatting
  (follow-up to #3010/#3013 and #2996), no round repro of its own.
- Task: `package: name: wireguard-dkms state: latest use: dnf` against a
  repo whose rpm carries no signature at all (the sparknsh.graylog_collector
  "#1673" failure class, now for a REPO package rather than a staged URL
  rpm).

**What diverged.** ansible's dnf module checks each downloaded package
itself (`module_utils/_embed/dnf.py`); `_sig_check_pkg`'s fatal statuses
(gpgres 2) raise `Failed to validate GPG signature for <str(po)>: <gpgerr>`,
where `str(po)` is `name-[epoch:]version-release.arch` with the epoch kept
when nonzero (dnf/base.py `_sig_check_pkg`: `Package %s is not signed` over
the cached file name, which carries no epoch). Krikri recovered the nevra
only from the transaction table's `@commandline` row - a repo package's row
carries the repo id there - so this failure fell through to the raw
`Failed to install <name>: <stderr>` dump with a stderr key; and the
`@commandline` recovery itself stripped nonzero epochs. The `Problem
opening package <file>` fatal (issue #3013's shape) additionally fell back
to the staged file's own `<stem><rand8>` name when no row matched.

**Fixture.** `fakelibs/dnf` is a minimal python-dnf stand-in whose
`Base._sig_check_pkg` returns the fatal `(2, "Package <file> is not signed")`
status with the epoch-carrying package name, so real ansible's embedded dnf
module reproduces the issue message. `fakebin/dnf`/`yum` give krikri's CLI
path the same transaction table (repo row, epoch column included) and the
undecorated fatal line. The local spec host has no dnf, so the task pins
`use: dnf` on both engines. `expected.out` was captured from real
ansible-core 2.21.6 via `bin/krikri-capture-case`.

**Fix.** `DnfInstallFailures` treats every `_sig_check_pkg` fatal text
(`Problem opening package`, `Package ... is not signed`, fatal
`Public key for ... is not installed`) as a GPG failure candidate, recovers
the nevra from the same line's decoration, then the table row matching the
named file's stem (repo packages), then the `@commandline` row (staged
files) - keeping nonzero epochs everywhere, as str(package) does - and
picks the entry ansible raised on (the requested package first, issue
#2244's install_set order) across decorated key failures and fatal checks
alike.
