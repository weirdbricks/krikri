# #2944 - a shared meta dependency re-runs when its parents take different vars

- Issue: https://github.com/weirdbricks/krikri/issues/2944
- Role shape: the `amtega.mysql` dependency graph from #2934's cold round,
  reduced to four minimal roles so the divergence is the graph alone
- Class: a task runs on krikri that ansible silently skips (extra TASK banner,
  result payload, recap counter: krikri `ok=5` where real reports `ok=4`)

**What diverged.** `wrapper` depends on `mid` (params `midvar: uno`) and on
`other` (params `othervar: dos`); both declare the same `dep` dependency with
identical own params (`tag: C`). Real ansible runs `dep` once - the second
reach is silently skipped - while krikri printed a second `dep` banner and
counted it.

**Why.** Ansible deduplicates a role invocation on
`Role#_get_hash_dict()`, whose `params` come from `get_role_params()` with no
dep chain - that is the role's OWN params only. krikri merged the declaring
role's invocation vars into each dependency's vars and then hashed that merged
bag into the dedup identity, so two parents with different params made one
identically-declared dependency look like two invocations. The merge is still
right for variable visibility (a dependency does see its declaring role's
params); only the identity is now formed from the dependency entry's own
declared vars.
