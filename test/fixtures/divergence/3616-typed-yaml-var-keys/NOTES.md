# #3616 - YAML inventory variable-name scalar keys stringified

- Issue: https://github.com/weirdbricks/krikri/issues/3616
- Area: YAML inventory var key typing

**What diverged.** YAML inventory `vars:` keys were inserted with `to_s`, so
`true`/`1.5`/`null` became plain strings and typed hostvars lookups missed,
while real keeps Python scalar key types (`Vault.yaml_key_text(...,
typed_keys: true)`). Top-level variable keys in YAML inventory and
group_vars/host_vars files now use the same typed-key encoding as nested
values. The cross-cutting bool/int key collision (`True == 1` in Python) is
not modeled in the string-keyed JSON store and is deliberately not tested.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
