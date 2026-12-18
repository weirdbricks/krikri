# #3028 - staged rpm untrusted key dumps raw stderr instead of the blanket shape

- Issue: https://github.com/weirdbricks/krikri/issues/3028
- Found by: source-level audit of the package-manager failure wrappers,
  no round repro of its own.
- Task: `dnf: name: <staged .rpm> state: present use_backend: dnf4` for a
  staged (commandline) rpm whose signature check says "a key might help".

**What diverged.** dnf 4.14's `_sig_check_pkg` reports the untrusted-key
status (sigresult 3) as "a key might help" (gpgres 1) even for a
commandline package, so the embedded dnf backend's GPG loop
(module_utils/_embed/dnf.py) calls `base._get_key_for_package` - which
raises ValueError("Unable to retrieve a key for a commandline package:
<str(po)>") for a `_from_cmdline` package (dnf/base.py). A ValueError is
not a dnf.exceptions.Error, so it escapes the loop's own catch into the
script's blanket `except Exception`, and the module reports it verbatim as
the msg with results [], rc 1 and no stderr/failures key. Krikri's last
resort was the raw "Failed to install packages" dump. The CLI's
gpgsigcheck catches the same ValueError and logs its text before raising
"GPG check FAILED".

**Fixture.** `fakelibs/dnf` is a minimal python-dnf stand-in whose
`Base._sig_check_pkg` returns the (1, "Public key for <file> is not
trusted") status and whose `Base._get_key_for_package` raises the same
ValueError dnf/base.py raises. `fakebin/dnf`/`yum`/`rpm` give krikri's CLI
path the dnf 4.14 output captured live on Rocky 9.9 (localpkg_gpgcheck on,
an rpmkeys stand-in reporting NOTTRUSTED). The local spec host has no dnf,
so `use_backend: dnf4` pins the backend on both engines. `expected.out`
was captured from real ansible-core 2.21.6 via `bin/krikri-capture-case`
and is byte-identical to a real ansible-core 2.21.6 + dnf 4.14.0 run in a
Rocky 9.9 container. The named
`tree-1.8.0-10.el9.x86_64.rpm` is a dummy file of any content (the
fakelibs never parse it): a staged .rpm spec whose file is unreadable
takes the plugin's own "Error occurred attempting remote rpm operation:
Could not open:" pre-check instead.

**Fix.** `DnfInstallFailures.commandline_key_failure_msg` claims the
"Unable to retrieve a key for a commandline package: ..." line and reports
it in the blanket handler's shape (msg = that line, results [], rc 1, no
failures key).
