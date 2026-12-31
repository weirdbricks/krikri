# #3798 - ansible.utils filter family ignores keyword arguments

- Issue: https://github.com/weirdbricks/krikri/issues/3798
- Role: none (found by the audit sweep of `src/krikri/krikri_jinja_filters.cr`,
  kind: engine); the case is the issue's minimal reproduction playbook, copied
  verbatim.
- Class: behavioural bug (wrong task results; two tasks failing where real
  succeeds)

**What diverged.** Every `ansible.utils.*` filter registration read only the
positional `args[0]`/`args[1]` and never merged `kwargs`, so the keyword
spellings of the family's options (`query`, `amount`, `index`, `offset`,
`test`, `delimiter`) were silently dropped: `ipaddr(query='network')` returned
the input unchanged, `ipmath(amount=5)` and the nth_usable filters' `offset=`
failed with their "not an integer" errors, `network_in_*`'s `test=` answered
false, `ip4_hex(delimiter=':')` ignored the delimiter, and
`ipsubnet(query=26, index=1)` returned the input. The real plugins merge
kwargs over the positional args (`data = dict(zip(keys, args[1:]));
data.update(kwargs)`) and argspec-validate the result (ansible.utils 6.0.0).

The `ipsubnet` task also exposed a second, positional-path gap in the shared
core: the real plugin re-parses the value through `netaddr.IPNetwork(v).cidr`
and recomputes vtype from the NORMALIZED value, so `'192.168.1.1/24'` becomes
`192.168.1.0/24` ("network") and `query=26` counts/indexes subnets of the
network - krikri typed the un-normalized parse ("address") and answered false
for `ipsubnet(26, 1)` positionally too. `IpAddrCore.ipsubnet` now normalizes
the parsed net before branching.

**Fixture.** The issue's minimal playbook verbatim (localhost, debug tasks).
The case ships the pinned ansible.utils 6.0.0 release's filter/
module_utils/plugin_utils tree under `envcoll/` (the same tree #2121's case
ships) with `ANSIBLE_COLLECTIONS_PATH=envcoll`, because the capture machine
has no system-wide install of the collection. Its `ansible.cfg` disables
deprecation warnings (#1591's precedent) and `env.txt` sets
`PYTHONWARNINGS=ignore` (#3845's precedent): real 2.21.6 prints
ansible.module_utils import deprecations for the collection's filter imports
and a CryptographyDeprecationWarning from its own _ssh_agent module - krikri's
baked spellings of the same import chain differ line-for-line (the baked set
carries an extra `to_native` line), which is a separate root cause from this
issue's and not something the case should pin.

**Expected output** is the issue's own real ansible-playbook 2.21.6 task
results, re-captured from the pinned core via `bin/krikri-capture-case`
(the recorded transcript matches the issue's pasted outputs task for task).