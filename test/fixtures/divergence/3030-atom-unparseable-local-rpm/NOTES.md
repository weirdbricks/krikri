# #3030 - robertdebock.atom: unparseable local rpm gets raw failures dump instead of remote-rpm wrap

- Issue: https://github.com/weirdbricks/krikri/issues/3030
- Role: robertdebock.atom (round round29960111)
- Task: `dnf: name: "/tmp/{{ atom_package }}" state: present disable_gpg_check: yes`
  with `/tmp/atom.x86_64.rpm` present but not an RPM.

**What diverged.** The role's download left a non-RPM file at the task's
path. Real ansible's dnf module hands every local .rpm file to libdnf's
`base.add_remote_rpms`, whose `except` wraps ANY failure as
`Error occurred attempting remote rpm operation: <e>` with `results: []`
and `rc: 1`. Krikri's readability pre-check only caught a MISSING file;
an existing file dnf could not parse went to the CLI, whose
`Can not load RPM file: <path>.` / `Could not open: <path>` lines fell
through to the raw `Failed to install packages` failures dump.

**Fixture.** `fakelibs/dnf` is a minimal python-dnf stand-in whose
`Base.add_remote_rpms` rejects a file without the RPM header magic with
the same `dnf.exceptions.Error("Could not open: <path>")` libdnf raises
(observed on Rocky 9 in the round). `fakebin/dnf` replays dnf 4.14's CLI
lines for the same unloadable file; `fakebin/rpm`/`yum` exit 1. The
`atom.x86_64.rpm` named by the play is HTML, the shape get_url left.
`expected.out` was captured from real ansible-core 2.21.6 via
`bin/krikri-capture-case`.

**Fix.** `DnfInstallFailures.local_rpm_load_failure_result` claims the
CLI's unloadable-file lines for a requested local rpm spec and reports
it through the shared `remote_rpm_failure_result` wrap, the same builder
the missing-file pre-check now uses.
