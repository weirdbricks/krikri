# #2039 - bertvv.samba: `package:` on a virtual name in check mode

- Issue: https://github.com/weirdbricks/krikri/issues/2039
- Role: `bertvv.samba` (ubuntu, round round29932500)
- Class: check-mode behavioural bug (task result: ansible `ok`, krikri
  `changed`)

**What diverged.** The role's `Install Samba packages` task
(`package: {name: '{{ samba_packages }}', state: present}`, where
`vars/os_Debian.yml` sets `samba_packages: [samba-common, samba,
samba-client]`) reported `changed` under `--check` on a host where the
packages were already installed, while real ansible reported `ok` - the
recap went `changed=3` vs `changed=2`. The real runs of both engines agreed;
only the check phase differed.

**Why.** `samba-client` is a purely virtual apt name on ubuntu (as it is on
this box): the apt cache has no entry of its own for it (Candidate:
(none)); it is provided solely by `smbclient`. apt.py's `package_status()`
resolves exactly that shape through the lone provider and, since the
provider is installed, treats the name as satisfied - it never lands on
apt-get's command line. krikri's `package:` apt pre-check only asked dpkg
about the literal names, and a purely virtual name has no dpkg record, so it
counted the list as not-installed and fell into the check-mode
`apt-get install --simulate` branch, whose reached-apt-get result is
`changed: true`. apt.cr already resolved the virtual name this way (issue
#1102); the `package:` dispatch is a separate plugin and never did.

**Fixture.** The role's failing task from `tasks/main.yml`, with two
local-run adaptations: `use: apt` pins the fact-derived backend (so no fact
gathering is needed) and `samba_packages` keeps only the two names that are
already satisfied on the test box - the list's `samba` is absent there, and
both engines report `changed` for it, which would pin nothing.
`samba-common` and `smbclient` (samba-client's sole provider) must be
installed on the machine replaying the case, which is how the round's host
looked at check time after its install phase. `--check` keeps the case from
mutating anything.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.

**Host independence (#2953).** The "installed on the machine replaying the
case" requirement above is gone: `env.txt` points `APT_CONFIG` and
`DPKG_ADMINDIR` at `aptroot/` (not `apt/`, which would shadow python's `apt` module), a private apt root whose dpkg database holds just
`samba-common` and `smbclient` (`Provides: samba-client`). Both the real apt
module and krikri's `package:` plugin still run their normal queries against
it. The host only needs apt, dpkg and python3-apt. `expected.out` was
re-captured with real ansible-core 2.21.6.
