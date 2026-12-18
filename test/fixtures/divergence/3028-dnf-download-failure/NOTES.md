# #3028 - dnf download failure dumps raw stderr instead of ansible's DownloadError shape

- Issue: https://github.com/weirdbricks/krikri/issues/3028
- Found by: source-level audit of the package-manager failure wrappers
  (the "Failed to install <name>: <stderr>" raw dump and its siblings),
  no round repro of its own.
- Task: `package: name: tree state: present use: dnf` against a repo whose
  package payload cannot be downloaded (metadata resolves, the rpm 404s).

**What diverged.** ansible's dnf module wraps `base.download_packages()`
in one `except dnf.exceptions.DownloadError` (module_utils/_embed/dnf.py)
and reports `Failed to download packages: {e}` where str(e) is the errmap
rendered one "<str(pkg)>: <error>" line per failing package
(dnf/exceptions.py DownloadError.errmap2str) - with the RESOLVED
transaction ("Installed: <nevra>" per install_set package) in `results`,
rc 1 and neither a stderr nor a failures key. Krikri's last resort was a
raw dump ("Failed to install <name>: <stderr>" with a stderr key in
plugins/package.cr), a shape ansible never prints. The CLI wraps the same
error itself ("Error downloading packages:" plus the errmap indented two
spaces per line, dnf/cli/cli.py) and main.py's ex_Error prints the
"Error: " prefix.

**Fixture.** `fakelibs/dnf` is a minimal python-dnf stand-in whose
`Base.download_packages` raises DownloadError with the captured errmap
(after marking/resolving the transaction real resolves). `fakebin/dnf`/
`yum`/`rpm` give krikri's CLI path the dnf 4.14 output captured live on
Rocky 9.9 (a local repo whose rpm file is missing but whose repodata still
names it - served over HTTP so librepo reports the irrecoverable download
error). The local spec host has no dnf, so `use: dnf` pins the backend on
both engines. `expected.out` was captured from real ansible-core 2.21.6
via `bin/krikri-capture-case` and is byte-identical to a real
ansible-core 2.21.6 + dnf 4.14.0 run in a Rocky 9.9 container.

**Fix.** `DnfInstallFailures.download_failure_msg` claims the CLI's
"Error downloading packages:" block (de-indenting it back to the errmap)
and reports it as "Failed to download packages: <errmap>" with the
caller's marking replay in `results` - the same empty-failures fail_json
wrapper shape a bare depsolve error uses.
