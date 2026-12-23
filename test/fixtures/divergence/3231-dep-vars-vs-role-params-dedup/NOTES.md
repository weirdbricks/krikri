# #3231 - a shared dependency runs twice when its two declarations split vars: vs a top-level param

- Issue: https://github.com/weirdbricks/krikri/issues/3231
- Role shape: reduced `amtega.docker_engine` dependency graph; `amtega.proxy_client`
  declares `amtega.check_platform` through `vars:`, while `amtega.reboot` declares
  it through a top-level param with the same values (`centos: 6`)
- Class: a task runs on real ansible that krikri skipped as a duplicate (missing
  TASK banner, result payload, recap counter: krikri `ok=4` where real reports `ok=5`)

**What diverged.** `wrapper` depends on `p1` and `p2`; both declare the same `leaf`
dependency with identical effective values, one as `vars: {check_platform_distributions: ...}`
and the other as a top-level `check_platform_distributions:` key. Real ansible runs
`leaf` twice; krikri deduplicated the second reach away.

**Why.** Ansible hashes a role entry's `vars:` mapping (`Base.vars`) and its top-level
role params (`RoleDefinition._split_role_params` -> `Role#_get_hash_dict` params) as
two separate components of the invocation identity, so the same values passed one way
and the other way are distinct invocations. krikri merged both forms into one map
before building its dedup key; the key now keeps the two components separate while
runtime variable visibility still sees the merged map.
