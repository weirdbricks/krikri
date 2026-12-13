# 2121 - r_pufky.pihole: ansible's plugin-loader alias deprecations

- Issue: https://github.com/weirdbricks/krikri/issues/2121
- Role: `r_pufky.pihole` (ubuntu), round `logs___1796079408/r_pufky_pihole`
  (the #2107 verification round; the issue's pasted transcript is #2107's
  Comcast role, which that fix made identical - this is the pihole
  divergence the same verification reported)

## What diverged

The role's `install | set deployment config` task renders
`setupVars.conf.j2`, whose

```jinja
PIHOLE_DNS_1={{ pihole_pihole_dns_1 }}
```

comes from a role default that filters the nameserver **list**:

```yaml
pihole_pihole_dns_1: "{{ ansible_dns.nameservers | ansible.utils.ipv4() | first | default('1.1.1.1') }}#53"
```

ansible-playbook printed two extra deprecations there, once per run:

```
[DEPRECATION WARNING]: Instantiating filter PluginLoader with aliases is deprecated. ...
[DEPRECATION WARNING]: Instantiating test PluginLoader with aliases is deprecated. ...
```

krikri printed none. An argument that is a list/dict is ansible's lazy
container wrapper; the ansible.utils filter hands its parameters to
`AnsibleArgSpecValidator`, and `ValidationResult.__deepcopy__` copies the
templar the wrapper carries. The templar's Jinja environment owns both
Jinja2Loaders, and ansible-core 2.21's `PluginLoader.__setstate__` re-runs
`__init__` with the loader's (empty) alias mapping, which displays the
deprecation. A str/int argument never reaches a copy, and Display dedupes
the text, so the pair prints once per run regardless of call count
(live-verified against ansible-core 2.21.6 + ansible.utils 6.0.0).

krikri now emits the pair when an `ansible.utils` ipaddr-family filter
receives a list (or, for the plugins without a pre-validation mapping
gate, a dict) argument, in the filter's own position: during the template
body walk, before the fact-read blocks ansible finalizes after it.

## Case

`playbook.yml` runs the role's template task (trimmed to `setupVars.conf.j2`
and the one default it needs). The nameserver list is pinned as a role
default instead of the gathered `ansible_dns.nameservers` so the case does
not depend on the replay host's `/etc/resolv.conf`; the filter, the
template task and the deprecation shape are unchanged. `env.txt` points
`ANSIBLE_COLLECTIONS_PATH` at the case's `envcoll/` tree, the pinned
ansible.utils 6.0.0 release's filter, module_utils and plugin_utils files
needed to resolve the name. Real's loader imports every file of that
filter directory while resolving it, so the three `ansible.module_utils`
deprecation lines print there too (cidr_merge.py's argspec import reaches
`_collections_compat`, fact_diff.py imports `to_text`, index_of.py imports
`to_native`, in that order); that keeps the case's trailer exactly the
shape the round printed. `expected.out` is `bin/krikri-capture-case`'s
capture from ansible-core 2.21.6.
