# #3160 - package: drops duplicate requested specs from dnf `failures`

- Issue: https://github.com/weirdbricks/krikri/issues/3160
- Role: daixijun.php (round round29964480, logs___1797868140)
- Task: `Install dependencies` (tasks/prepare.yaml:32, `package:` over
  `php_dependencies`, which lists `bison-devel` twice)
- Class: tier 2 structured output - result payload (`failures`) differs from
  ansible-core 2.21.6.

**What diverged.** Ansible's dnf backend marks every requested spec in
request order and appends one `failures` entry per occurrence, so the
duplicated `bison-devel` appears twice - 8 entries where krikri reported 7.
dnf's own CLI prints each missing spec only once; the shared parser
`DnfInstallFailures#parse_dnf_install_failures` already re-expands parsed
entries against a `requested` list, and the dnf/yum `RpmPackage` path
passes its request list (issue #213), but `package:`'s separate dnf failure
path called it without `names`.

**Fixture.** The local spec host has no dnf, so `use: dnf` pins the backend
on both engines while `fakelibs/dnf` is a minimal python-dnf stand-in whose
`Base.install` raises MarkingError for every spec (`mariadb-devel` with the
modular-filtering wording) and `fakebin/dnf`/`yum`/`rpm` give krikri's CLI
path the matching dnf 4.14 output. `expected.out` was captured from real
ansible-core 2.21.6 via `bin/krikri-capture-case`.
