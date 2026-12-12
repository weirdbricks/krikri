# 2577 - firewalld: validation order on a host whose daemon is down

- Issue: https://github.com/weirdbricks/krikri/issues/2577
- Module: `ansible.posix.firewalld` (ansible.posix 2.1.0, ansible-core 2.21.6)
- Class: parameter/validation ordering before any transaction

Real's main() runs, in order: AnsibleModule's argument validation, the
`firewall` bindings import gate (`sanity_check`), the twisty
`offline`/`permanent`/`immediate` checks, the `port`/`port_forward` parsing,
the present/absent guard, and only then the transactions - which are the
first code that resolves the default zone.

krikri resolved the default zone before that validation. On a host whose
`firewall` python bindings are installed but whose daemon is not running and
whose `/etc/firewalld` + `/usr/lib/firewalld` carry no `firewalld.conf` (this
repo's Debian development hosts), that order replaced real's

    firewall is not currently running, unable to perform immediate actions without a running firewall daemon

with krikri's own

    missing required argument: zone (and no default zone could be determined)

The reordering also moves the malformed-port error ahead of any daemon or
zone work, matching real's own sequence: a `permanent: true` request on this
host passes the offline validation and then fails `improper port format
(missing protocol?)` without ever touching a zone.

## Fixture

`stub/firewall` is the same daemon stand-in the runtime cases use, except
`FirewallClient()` raises (which is how the real module auto-detects
`fw_offline`) and `firewall/core/fw.py` is the minimal offline `Firewall`
the module falls back to - these tasks all stop inside the validation, so
`start()` is the only method ever reached. `fakebin/firewall-cmd --state`
answers "not running" with firewalld's own NOT_RUNNING exit code 252.
`expected.out` was captured with `bin/krikri-capture-case` from
ansible-core 2.21.6 + ansible.posix 2.1.0.

Note: the pre-fix failure is only observable where no `firewalld.conf` can
be read (as on this box); on a host that has one, both orders print real's
validation error, so this case is a regression pin for the ordering change
rather than an engine-independent property of the message.
