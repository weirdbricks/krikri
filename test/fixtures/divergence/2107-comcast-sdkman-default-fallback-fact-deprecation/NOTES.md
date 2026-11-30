# 2107 - Comcast.sdkman: no deprecation for a set_fact default() fallback to a fact

- Issue: https://github.com/weirdbricks/krikri/issues/2107
- Role: `Comcast.sdkman` (ubuntu), round `round29934503`
- Evidence: `logs___1796067942/Comcast_sdkman/compare_cold.diff`

## What diverged

The role's install tasks copy two gathered facts into set_fact names
through a `default()` fallback:

```yaml
- name: Set SDKMAN user/group vars
  set_fact:
    sdkman_user: '{{ sdkman_user | default(ansible_user_id) }}'
    sdkman_group: '{{ sdkman_group | default(ansible_user_gid) }}'
```

ansible stores the object its value template produced, and when the
filter's input is undefined the `default()` branch hands back the
injected fact's own tagged value - so every later render of the name
trips the INJECT_FACTS_AS_VARS deprecation again, Origin'd at that read
(the role's `owner:`/`group:`, its `become_user:` and the `sdkman.yml`
template all printed one). krikri's write-provenance check only knew a
bare fact copy or a `vars`-dict read, so it treated the fallback as a
fresh untagged value and printed only the write's block.

The fix records the write-time decision - the pre-write scope is the only
place that can say whether the `default()` fallback was taken, since the
read sees the name already defined by the set_fact itself. The role's
block also renders the same copies in both its `become:` and its
`become_user:` keyword: PlayContext templates those as two separate
operations, in that order, so `become_user:` now registers its own
templating site (and the two keywords resolve in PlayContext's declared
order) - krikri printed neither block for that pair.

## Case

`playbook.yml` runs the role's install tasks trimmed to the reads that
diverged: the verbatim `Set SDKMAN user/group vars` task, the
`Download SDKMAN`/`Run SDKMAN script` block's `become:`/`become_user:`
keywords (with a debug standing in for the module tasks, which would need
the network and root) and the `Fix permissions on SDKMAN_DIR` task whose
`owner:`/`group:` render the two names. `become: yes` is dropped from the
file task and `sdkman_dir` points into the scratch tree, so it runs as the
invoking user instead of touching `/usr/local/sdkman` as root.
`expected.out` is `bin/krikri-capture-case`'s capture from ansible-core
2.21.6: the write's two blocks, the block's `become:` and `become_user:`
blocks in that order, then one block per read in the file task.
