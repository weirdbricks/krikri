# #2610 - package_facts' apt manager: read python-apt's cache, not dpkg-query

- Issue: https://github.com/weirdbricks/krikri/issues/2610
- Class: krikri `package_facts` (apt manager) diverging from
  `ansible.builtin.package_facts` on `ansible_facts.packages`

**Verified against real ansible-playbook 2.21.6** (capture tool above), and
against a direct real-vs-krikri run on the reporting host (Debian trixie +
Linux Mint repositories; 2751 installed packages).

## What diverged

`ansible_facts.packages` differed in three ways on the same host, all from
krikri reading the facts out of `dpkg-query -W` while real reads them out of
python-apt's cache (`package_facts.py`'s `APT`, a `RespawningLibMgr` over
`apt.Cache()`):

1. **`deinstall ok config-files` leftovers were reported.** `dpkg-query -W`
   lists every package in dpkg's status file, including the ones a removal
   leaves behind with their conffiles. python-apt's `is_installed` is false
   for exactly those, so real omits them - 2755 entries from krikri against
   2751 from real (`evolution-data-server`, `modemmanager`,
   `switcheroo-control`, `touchegg` here).
2. **`origin` was one host-wide value.** The plugin read the first
   `/var/lib/apt/lists/*_InRelease`'s `Origin:` and stamped it on every entry.
   Real reports `installed.origins[0].origin`, i.e. the Release-file Origin of
   the apt index that supplied that exact version, `""` when no index has it
   (a locally installed .deb). On a host with more than one repository the
   single value is wrong for every package from the other one: 169 of this
   host's entries said `Debian` where real said `linuxmint` (145 packages),
   and the 24 packages no index lists said `Debian` instead of `""`.
3. **`category` came from dpkg's status file.** A package's `Section` there is
   the one its installed `.deb` carried; apt merges the archive's Packages
   index over it, and real reports the *archive's* value. 51 entries differ
   here - `caribou` is one: python-apt says `gnome`, dpkg says `oldlibs`;
   the gir1.2-* packages moved the other way.

Foreign-architecture packages were also keyed without apt's `name:arch`
suffix, which real's `cache.keys()` produces (`name` field included).

## Why the gatherer now runs python-apt

Real's facts *are* `[pk for pk in cache.keys() if cache[pk].is_installed]`
followed by `installed.version/architecture/section/origins[0].origin`; no apt CLI
reports per-package origin and section in one pass, and apt keeps its index
files in whatever compression `Acquire::GzipIndexes` and the mirror
offered (`*_Packages.lz4` in container images), so re-deriving them would be a
second libapt. python3-apt is not a new dependency: this manager is already
unusable unless some target python imports it (the `#276`/`#2029` gate), which
is real's own availability rule. The interpreter picked is real's order too -
the task's pinned/discovered one first, then the `/usr/bin/python3` real
respawning into - so the facts come from the same python real would have run
the module under.

## The case

The package database is a case input: `fakeapt/apt.py` is a stand-in for
python-apt (the apt-manager equivalent of 1724's `rpm` stub) holding four
records chosen to make a dpkg-query-based reader disagree with apt on every
point above:

- `alpha`: installed normally, one repository;
- `beta:i386`: a foreign-architecture package from the host's second
  repository (`origin: linuxmint`), so the key must be `name:arch`;
- `gamma`: installed from a local .deb, so no apt index lists it and the origin
  is `""`;
- `delta`: in the cache but **not** installed (a `deinstall ok config-files`
  leftover), which must not appear in the facts at all.

The playbook's `environment: PYTHONPATH` puts the stub ahead of the real
python-apt for the module process; both engines read the same records. Before
the fix krikri dumped this host's 2755 dpkg packages and the replay failed on
the first package.

`expected.out` was captured with `bin/krikri-capture-case` from ansible-core
2.21.6, never from krikri.
