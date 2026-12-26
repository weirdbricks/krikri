# #3546 - kurron.plex: apt deb: reinstalls a half-configured package

- Issue: https://github.com/weirdbricks/krikri/issues/3546
- Role: `kurron.plex` (ubuntu), round `round29970618`
- Class: behavioural bug (warm rerun failed where ansible was ok)

**What diverged.** The role's "Install Plex" task uses `apt: {deb: ...}`.
On the cold run the package's postinst failed, leaving the package
half-configured (dpkg STATE `F`, Status-Abbrev `iF`). On the warm rerun
real ansible reported `ok` (it skips the install), while krikri ran
`dpkg -i` again and failed.

**Why.** Ansible's `install_deb()` checks python-apt's
`Package.installed`, which is `current_ver is not None`. dpkg populates
the current version for every state except not-installed (`n`) and
config-files (`c`) - including half-configured (`F`). krikri's shared
dpkg probe decided "installed" from STATE `i` only, so it treated the
half-configured package as absent and reinstalled it.

**Fixture.** The failing `apt:` task against a minimal `.deb` with a
shipped dpkg status DB holding `krikri-spec-deb` in half-configured
state; `bin/dpkg` and `bin/dpkg-query` doubles keep the run from mutating
the host, and `APT_CONFIG` points python-apt at the same status DB.
`expected.out` was captured with `bin/krikri-capture-case` from
ansible-core 2.21.6.
