# #3799 - ansible.utils filters silently accept unknown keyword arguments

- Issue: https://github.com/weirdbricks/krikri/issues/3799
- Role: none (found by the audit sweep of `src/krikri/krikri_jinja_filters.cr`,
  kind: engine); the case is the issue's minimal reproduction playbook, copied
  verbatim.

**What diverged.** The `ansible.utils.*` registrations ignored unknown
keywords entirely instead of argspec-validating the merged data the way the
real plugins' `AnsibleArgSpecValidator` does (ansible.utils 6.0.0), so
`ipaddr(bogus=1)`, `ipmath(5, bogus=1)` and `ip4_hex(bogus='x')` returned
results instead of failing with:
`The filter plugin 'ansible.utils.<name>' failed: ['bogus. Supported
parameters include: <sorted options>.']`.

**Fix.** `IpAddrCore.unsupported_kwargs_message` carries each filter's
documented option set; both the krikri-jinja registrations and the
FilterEngine family branch refuse any keyword outside it with the
argspec-validator message (sorted unsupported keys, sorted supported options,
Python list repr).

**Fixture.** The issue's minimal playbook verbatim. It reuses #3798's shipped
ansible.utils 6.0.0 tree (`envcoll/`), `ansible.cfg` and `env.txt`; its
`expected.out` is captured from pinned ansible-core 2.21.6 with
`bin/krikri-capture-case`.
