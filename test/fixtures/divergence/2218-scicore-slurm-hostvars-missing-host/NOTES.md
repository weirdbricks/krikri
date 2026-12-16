# 2218 - scicore.slurm: `hostvars[<missing host>]` blamed as a dict attribute miss

- Issue: https://github.com/weirdbricks/krikri/issues/2218
- Role: `scicore.slurm` (ubuntu), round `round29936766`
- Evidence: `logs___1796203491/scicore_slurm/compare_cold.diff`

## What diverged

The role's first task adds every slurm host to `/etc/hosts`:

```yaml
- name: Add slurm master to /etc/hosts
  ansible.builtin.blockinfile:
    dest: /etc/hosts
    marker_begin: "BEGIN slurm master host"
    marker_end: "END slurm master host"
    block: |
      {{ hostvars[slurm_master_host]['ansible_default_ipv4']['address'] }}  {{ slurm_master_host }}
```

`slurm_master_host` defaults to `slurm-master.cluster.com`, a name the
benchmark inventory does not carry, so the hostvars lookup fails and the
task fails during arg finalization on both engines. The failure TEXT
differed: ansible's hostvars is not a plain dict - `HostVars.raw_get`
returns `_jinja_bits._undef("hostvars[%r]")` for a host the inventory does
not have, so the reported error is that undefined's own text,
`hostvars['slurm-master.cluster.com']`. krikri's hostvars is a plain dict,
so it reported a dict attribute miss on the host name instead
(`object of type 'dict' has no attribute 'slurm-master.cluster.com'`).

The same missing entry also produced one EXTRA `INJECT_FACTS_AS_VARS`
deprecation block: ansible tags the fact values it injects at the top
level, and only an EXISTING hostvars entry hands one back, while krikri's
pre-render fact-read scan took the host key on trust and warned for a host
that is not there (the block appeared a third time, Origin'd at the
`block:` value). ansible printed the block only for the two
`when:` conditions' own `ansible_virtualization_type` reads.

## Case

`playbook.yml` is the role's own task inside its own block and `when:`,
verbatim, with `dest` adapted to a scratch file under `playbook_dir` so a
future working render could never touch the real `/etc/hosts`.
`expected.out` is `bin/krikri-capture-case`'s capture from ansible-core
2.21.6.

Live-verified against 2.21.6: `hostvars['nope.cluster.com']` (literal or
via a variable key, bare or deeper in the chain) fails with
`hostvars['nope.cluster.com']`, while the same read on a host that DOES
exist still reports the HostVarsVars attribute wording and still prints
the deprecation.

**Host independence (#2950).** `ansible_virtualization_type` is pinned by
`library/pin_virtualization_facts.py`; the case's `when:` excludes container
guests, and CI runs the suite in one. `expected.out` re-recorded.
