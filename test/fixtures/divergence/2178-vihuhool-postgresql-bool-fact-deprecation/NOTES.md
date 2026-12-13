# 2178 - vihuhool.postgresql: fact deprecation for a boolean fact

- Issue: https://github.com/weirdbricks/krikri/issues/2178
- Role: `vihuhool.postgresql` (ubuntu), round `round29936025`
- Evidence: `logs___1796155082/vihuhool_postgresql/compare_cold.diff`

## What diverged

The role's `defaults/main.yml` derives its authentication method from a
gathered fact:

```yaml
postgresql_auth_method: "{{ ansible_fips  | ternary('scram-sha-256', 'md5') }}"
```

and `postgresql_hba_entries` embeds that value in two of its entries, which
`templates/pg_hba.conf.j2` renders through `{{ client.auth_method }}`.

`ansible_fips` is a BOOLEAN fact. ansible-core tags the injected fact VALUE
to raise the INJECT_FACTS_AS_VARS deprecation on access, and its datatag
module lists booleans and nulls as untaggable
(`_untaggable_types = {type(None), bool}`), so a fact holding one can never
carry the tag and reading it never warns. krikri keyed the warning on the
name alone, so the hba render printed an extra INJECT_FACTS_AS_VARS block,
Origin'd at `defaults/main.yml:14:25` - the 541 bytes of extra output the
round's PLAY RECAP diff shows.

Live-verified against 2.21.6: `{{ ansible_fips }}`, `when: not
ansible_fips`, `hostvars['localhost'].ansible_fips` and a `set_fact` copy of
it all print nothing, while the same shapes over the STRING fact
`ansible_os_family` print their block.

## Case

`playbook.yml` runs a copy of the role's `defaults/main.yml`,
`templates/pg_hba.conf.j2` and its one configure task verbatim; the role's
setup tasks install and configure PostgreSQL, so they are left out, and the
task's `dest` is moved into the case's own tree with `owner`/`group`/`notify`
dropped (the case host has no postgres user or service). `expected.out` is
`bin/krikri-capture-case`'s capture from ansible-core 2.21.6: real prints no
deprecation block at all for this render.
