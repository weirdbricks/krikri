# 2075 - PowerDNS.pdns: a looped include_vars: item that reads a fact

- Issue: https://github.com/weirdbricks/krikri/issues/2075
- Role: `PowerDNS.pdns` (ubuntu), round `logs___1796026179`
- Evidence: `logs___1796026179/PowerDNS_pdns/compare_cold.diff` (block 33; the
  same block reappears warm and under `--check`)
- Divergence: real prints an INJECT_FACTS_AS_VARS block for the first task's
  loop item; krikri printed none for it (the later `when:` blocks matched).

## What diverged

`tasks/main.yml`'s first task is a literal `loop:` list whose first entry reads
a top-level fact:

```
 3   include_vars: "{{ role_path }}/vars/{{ item }}"
 4   loop:
 5     - "{{ ansible_os_family }}.yml"
 6     - "{{ ansible_distribution }}.yml"
```

Real warns once, Origin'd at the entry that named the fact (6:7). krikri
rendered that entry - the items ran in order - but printed no block at all:
the dedicated `include_vars:` parser never recorded which keyword carried the
literal item list, so the item render had no loop-source site to attribute the
read to and the unplaceable read stayed silent (the same task written with
`with_items:` warned, because that branch did set the keyword).

The `include_tasks:` parser had the same omission for both `loop:` and
`with_items:`, so a looped include_tasks: whose item reads a fact printed none
where real prints one.

## Case

`playbook.yml` runs the role's first task only, verbatim from
`tasks/main.yml:3-12` of the round's role tree (the rest of the role installs
packages and starts services, which cannot run in-process).
`expected.out` is `bin/krikri-capture-case`'s capture from ansible-core 2.21.6.

## Host independence (issue #2951)

`library/pin_distro_facts.py` pins the distro facts the case reads, as injected
module facts, so the transcript does not depend on the recording host.
