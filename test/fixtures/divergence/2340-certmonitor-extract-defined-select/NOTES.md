# 2340 - chrisvanmeer.certmonitor: extract's getitem miss is the undefined marker

- Issue: https://github.com/weirdbricks/krikri/issues/2340
- Role: `chrisvanmeer.certmonitor` (1.0.4, rocky), round round29940462,
  krikri 0.9.3472 at commit da6146d388d8.

## What diverged

`tasks/main.yml`'s "Combine all expiring certificates into one list" builds
one list out of every play host's own expiring-certificate list:

```yaml
expiring_certs_full: >-
  {{ ansible_play_hosts_all
  | map('extract', hostvars, 'expiring_certs')
  | select('defined')
  | flatten
  | list }}
```

`expiring_certs` is only set by the role's earlier `loop: {{ _expiring_certs }}`
set_fact, which does not run at all when no certificate is expiring - so on
this host no hostvars entry carries it. ansible's extract is a bare
`container[item]`, so Jinja's Environment.getitem swallows the LookupError and
answers the undefined marker; `select('defined')` drops it and the task is
`ok` with `expiring_certs_full: []`, and the next task's `when:` skips.

krikri raised the miss inside the filter instead, so the task failed arg
finalization with

    Error while resolving value for 'expiring_certs_full': object of type 'HostVarsVars' has no attribute 'expiring_certs'

and the play stopped (exit 2 where real exits 0).

## Case

The role's combine and debug tasks are copied verbatim; the
certificate-gathering tasks ahead of them (a `find` plus
`community.crypto.x509_certificate_info` over the host's real certificates)
only decide which fact each host ends up carrying, so the case starts from
the state they leave behind on a host with nothing expiring.
`gather_facts: false` keeps the run independent of the local machine's facts.
