# #2417 - ansibleguy.sw_nextcloud: an assert that: value failure lost its cause record

- Issue: https://github.com/weirdbricks/krikri/issues/2417
- Role: `ansibleguy.sw_nextcloud` (rocky), round `round29942802`
- Evidence: `logs___1796565585/ansibleguy_sw_nextcloud/compare_cold.diff`
- Class: output gap (the [ERROR] chain's second and third records, 39 bytes short)

## What diverged

The role's first task asserts on `NC_CONFIG.hostnames`, and `NC_CONFIG` is
itself a role default whose value renders an undefined variable:

```yaml
NC_CONFIG: "{{ defaults_nc | combine(nextcloud, recursive=true) }}"
```

Real ansible meets `nextcloud` only INSIDE that value, so its 2.21.6 chain
keeps the failing that: item as the second record but collapses its text to
the bare period form (`Error while evaluating conditional.`) and adds a third
record - `'nextcloud' is undefined`, pinned at the default's own definition
(`defaults/main/2_merge.yml:3:12`). krikri printed the two-record shape with
the whole wording in the second record, so both the shortened middle link and
the defining-site cause were missing.

The same shape already existed for `when:` clauses (krikri's when: chain got
it in issue #2350's neighbourhood); only the assert `that:` emitter lacked
it. Both emitters now share `Krikri::ConditionalUndefinedCause` and
`TaskExecutor#conditional_undefined_cause_origin`, and the executor resolves
the definition's Origin into `_ansible_that_cause_origin` for the display
path, which owns no var layers.

## Case

`playbook.yml` is the round's own `roles: [ansibleguy.sw_nextcloud]` play
adapted to localhost. `roles/ansibleguy.sw_nextcloud/defaults/main/` is
verbatim from the round's `work/roles/` (both files are needed: 1_main.yml
defines `defaults_nc`, 2_merge.yml the failing `NC_CONFIG`), and
`tasks/main.yml` is trimmed to the failing assert, kept on its original lines
so the Origin positions match. The failure happens while the assert's
conditional is evaluated, so nothing runs on the host. `expected.out` is
`bin/krikri-capture-case`'s capture from ansible-core 2.21.6.
