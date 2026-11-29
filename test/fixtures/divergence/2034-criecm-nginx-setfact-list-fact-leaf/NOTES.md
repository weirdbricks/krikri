# 2034 - criecm.nginx: a set_fact list leaf that reads a fact, and its reads

- Issue: https://github.com/weirdbricks/krikri/issues/2034
- Role: `criecm.nginx` (ubuntu), round `logs___1795945091`
- Evidence: `logs___1795945091/criecm_nginx/compare_cold.diff` (block 31; the
  same block reappears warm and under `--check`)
- Divergence: three INJECT_FACTS_AS_VARS blocks on the ansible side, one on
  krikri's

## What diverged

`tasks/main.yml`'s three monitor tasks each read a top-level fact:

```
159   set_fact:
160     tmpmon:
161       - proto: http
162         name: '{{ ansible_fqdn }}'      # real: 162:15, krikri: 161:9
...
168     to_monitor: '{{ to_monitor | ... union(tmpmon) }}'   # real: 168:17, krikri: none
...
173     var: to_monitor                 # real: 173:10, krikri: none
```

ansible-core tags fact VALUES, not names: the first task's `name:` leaf stores
the injected `ansible_fqdn` value itself, and the tags survive the list literal
and the new list `union()` builds from it. So real warns at the leaf's own
token when it templates that leaf, and again at each later task that reads the
stored list. krikri printed one block, named the list ITEM line it sat under
(161:9), and treated the stored list as an ordinary untagged value, so the two
later reads printed nothing at all.

## Case

`playbook.yml` runs the role; `roles/criecm.nginx/tasks/main.yml` is
`tasks/main.yml:158-173` of the round's role tree verbatim (the rest of the
role installs nginx and configures sites, which cannot run in-process).
`expected.out` is `bin/krikri-capture-case`'s capture from ansible-core 2.21.6.
