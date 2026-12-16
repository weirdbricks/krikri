# #2975 - setup hardcoded ansible_selinux.policyvers to "unknown"

- Issue: https://github.com/weirdbricks/krikri/issues/2975
- Role: `juju4.misp` (round `logs___1797449016/juju4_misp`, Rocky 9)
- Class: output gap - the selinux fact dictionary printed by the role's
  debug tasks differed in one value.

**What diverged.** On an SELinux-enabled host, real ansible's
SelinuxFactCollector stores libselinux's `security_policyvers()` return
value, an integer (`33` on the round's Rocky host) read from selinuxfs's
`policyvers` file. Krikri's fact gatherer hardcoded `"unknown"` there,
so both `ansible_facts['selinux']` and `ansible_facts.selinux` printed
`"policyvers": "unknown"` in place of `"policyvers": 33`.

**Fix.** `FactsGatherer` reads the policy version as an integer from
`<selinuxfs>/policyvers` (falling back to `"unknown"` only when missing or
unparsable, matching real's exception branch). The selinuxfs and
`/etc/selinux/config` paths gained the same `KRIKRI_SELINUX_*` spec seams
`plugins/selinux.cr` already uses so a sandbox without SELinux can reach
the enabled branch.

**Fixture.** `fakelib/sitecustomize.py` injects fake
`ansible.module_utils.compat.selinux` bindings (enabled, policyvers 33,
enforcing, targeted) for real ansible, since the compat wrapper loads
`libselinux.so.1` via ctypes and never imports a PYTHONPATH `selinux.py`.
Krikri reads the same state from `fakeselinux/policyvers`,
`fakeselinux/config` and `fakebin/getenforce` through `env.txt`.
`expected.out` was captured from real ansible-core 2.21.6 via
`bin/krikri-capture-case`; replayed without the fix it prints `"unknown"`.
