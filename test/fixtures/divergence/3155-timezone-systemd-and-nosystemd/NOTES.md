# #3155 - community.general.timezone byte-for-byte audit

- Issue: https://github.com/weirdbricks/krikri/issues/3155
- Class: compatibility audit (community.general 12.5.0, ansible-core 2.21.6)

## What diverged

- The alias `rtc` must overwrite `hwclock` and warn when both are given;
  explicit-null values are skipped from the planned set (while `hwclock:
  null` still fails choices with `got: None`).
- Systemd command logging joins the argv unquoted (`executed \`... set-timezone
  Etc/UTC\``), and `timedatectl status` is cached per phase and checked with
  `check_rc=True`: a failing status/set surfaces basic.py's run_command
  failure shape (`cmd`/`rc`/`stdout`/`stderr`) rather than an empty
  scrape or a bare stderr message. A status output matching neither regex
  crashes with Python's `'NoneType' object has no attribute 'group'`.
- The "still not desired state" abort formats planned/after as Python dict
  reprs (`{'name': 'Etc/UTC'}`), not Crystal's `=>` hash text.
- community.general 12.5.0's nosystemd backend resolves `hwclock` even for
  a name-only task (after the zone check and `cp`), so the fail order is
  zone -> cp -> hwclock -> ln; get_bin_path only appends the sbin dirs
  (never /bin or /usr/bin).

## Fixture

`fakebin/timedatectl` drives the systemd branch against scratch state
files; the nosystemd tasks use `empty/` and `cp_hw_no_ln/` helper dirs and
stop at the missing-binary lookup, so no host timezone configuration is
changed. `expected.out` was captured with `bin/krikri-capture-case` from
ansible-core 2.21.6 + community.general 12.5.0 (captured with
`ANSIBLE_COLLECTIONS_PATH=$HOME/.ansible/collections`).
