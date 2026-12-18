# #3028 - dnf blanket failures dump raw stderr instead of ansible's exception text

- Issue: https://github.com/weirdbricks/krikri/issues/3028
- Found by: source-level audit of the package-manager failure wrappers
  (the "Failed to install <name>: <stderr>" raw dump in plugins/package.cr
  and the "Failed to install packages" raw dump in
  src/krikri/plugin_helpers/rpm_package.cr), no round repro of its own.
- Tasks: `package: name: tree state: present use: dnf` against a repo
  whose package payload cannot load (the local-repo checksum
  verification), and `dnf: name: busybox state: present use_backend: dnf4`
  into a transaction rpm refuses to run.

**What diverged.** Every dnf exception the embedded dnf backend
(module_utils/_embed/dnf.py) does not classify itself escapes to its
blanket `except Exception`, which reports str(e) verbatim as the msg -
the same text dnf/cli/main.py's ex_Error prints after "Error: " - with
results [], rc 1 and neither a stderr nor a failures key. The two texts
pinned here are plain dnf.exceptions.Error raises from dnf/base.py:
`_select_remote_pkgs`' local-repo verification ("Some packages from local
repository have incorrect checksum", captured live) and `_run_transaction`'s
global failure ("Could not run transaction.", text source-pinned from
dnf/base.py + dnf/cli/main.py). Krikri's last resorts were invented
strings ("Failed to install <name>: <stderr>" with a stderr key,
"Failed to install packages" with the CLI's error lines in `failures`),
neither of which ansible-core 2.21.6 ever prints.

**Fixture.** `fakelibs/dnf` is a minimal python-dnf stand-in whose
`Base.download_packages` raises the local-repo Error for `tree` and whose
`Base.do_transaction` raises the transaction Error for anything else.
`fakebin/dnf`/`yum`/`rpm` give krikri's CLI path both captured CLI
failures (the tree one captured live on Rocky 9.9 with ansible-core 2.21.6
+ dnf 4.14.0; the "Could not run transaction." block source-pinned from
dnf/base.py's "Transaction couldn't start:" criticals and main.py's
ex_Error). The local spec host has no dnf, so `use: dnf` /
`use_backend: dnf4` pin the backend on both engines. `expected.out` was
captured from real ansible-core 2.21.6 via `bin/krikri-capture-case`; the
tree line is byte-identical to the real Rocky 9.9 container capture.

**Fix.** `DnfInstallFailures.blanket_error_failure_msg` claims the CLI's
final "Error: <text>" line (excluding the two CLI-only aggregates
"GPG check FAILED" and "Transaction failed", which ansible's module never
reports) and reports it in the blanket handler's shape - the last-resort
twin of repo_metadata_failure_msg/transaction_test_failure_msg - so the
raw dumps only survive for output no known class claims.
