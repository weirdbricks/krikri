# #2679 - ansible_distribution_version loses its minor version

- Issue: https://github.com/weirdbricks/krikri/issues/2679
- Class: distribution facts (Debian family)

**Verified against real ansible-playbook 2.21.6** on Debian trixie
(`/etc/os-release` `VERSION_ID="13"`, `/etc/debian_version` `13.7`,
in the `kpg-img-real-debian:f133c54c9e8fe3b3` container): real reports
`dist=Debian ver=13.7 major=13 minor=7 release=trixie`. The pre-fix
krikri binary in the matching krikri container reported `ver=13` with
the same major/minor/release, and the fixed binary reports `ver=13.7`.

Real's file parse (`parse_distribution_file_Debian`) sets only
`distribution_minor_version`; its generic guess is already the fuller
string because `get_distribution_version()` uses
`distro.version(best=True)` for Debian, which reads `/etc/debian_version`.
Krikri's parse supplies the version itself from the bare os-release
`VERSION_ID`, so it must append the minor or it stays at `"13"`. The
append is gated on the current version being exactly the matching
major, so derivatives whose version is unrelated (LMDE's `"7"` against
a 13.x `debian_version` - verified live on LMDE 7 where both engines
report `ver=7` with no minor fact) and versions already carrying a
minor are untouched.

**This case cannot replay in-process:** both engines read the host's
real `/etc/os-release` and `/etc/debian_version` (no env/path override
exists), and the suite host is LMDE 7, not Debian trixie, so an
in-process `expected.out` would pin LMDE's `"7"` and pass before and
after the fix. The case therefore lives in `live/cases.txt` for a
real Debian-host round; the logic krikri owns is pinned in-process by
the `.apply_debian_minor_version` cases in
 `test/unit/distribution_facts_test.cr` (trixie `13.7`, derivative
untouched, already-minor untouched, no-debian_version, non-Debian
untouched). The case is therefore recorded as a live-only `task.yml`
(debug task against gathered facts) rather than a replayable
`playbook.yml`, and `live/cases.txt` schedules it - see that entry.
