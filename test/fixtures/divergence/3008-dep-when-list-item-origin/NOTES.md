# #3008 - davidalger.multi_redis: a list-form dependency when: Origin is the item token

- Issue: https://github.com/weirdbricks/krikri/issues/3008
- Role: `davidalger.multi_redis` (ubuntu), round `round29958569`
- Evidence: `logs___1797510577/davidalger_multi_redis/compare_cold.diff`
- Class: output gap (INJECT_FACTS_AS_VARS Origin column differs)

## What diverged

`davidalger.multi_redis`'s `meta/main.yml` gates its `davidalger.repo_ius`
dependency on a list-form `when:`:

```yaml
  - role: davidalger.repo_ius
    when:
      - ansible_distribution_major_version|int <= 7
      - use_davidalger_repo_ius | default(true)
```

When the first item read `ansible_distribution_major_version`, real
ansible-core 2.21.6 reported the deprecation Origin at the item's scalar token
(`:5:9`, past the `- `), while krikri pointed at the sequence's dash (`:5:7`).

## Case

The dependency and role are trimmed to `debug` tasks (no host state), keeping
the meta `when:` list shape verbatim except the first comparison is `<= -1` so
it is false on every host (a true item would run or skip depending on the
host's distribution version). `expected.out` is `bin/krikri-capture-case`'s
capture from ansible-core 2.21.6.
