# #2446 - naftulikay.vagrant-base: naftulikay.base runs twice in real, once in krikri

- Issue: https://github.com/weirdbricks/krikri/issues/2446
- Role: `naftulikay.vagrant-base` (round `logs___1796666191`, rocky)
- Class: a role's task stream ran on one side only (missing tasks)

**What diverged.** `naftulikay.vagrant-base`'s `meta/main.yml` declares its
dependencies as `- src: naftulikay.base` / `- src: naftulikay.time`, and
`naftulikay.time` declares the same base role as `- role: naftulikay.base`.
Real ansible runs `naftulikay.base`'s two tasks twice (once per dependency
edge); krikri deduplicated the second edge away, printing those two tasks
once and reporting `ok=10` where real reports `ok=12`.

**Why.** Ansible turns every role-entry key that is not a `RoleInclude` field
attribute into a role *param*, and the identity an invocation is
deduplicated on (`Role#_get_hash_dict`: name, path, params, when, tags, vars,
from_files) includes those params. `src`/`scm` are galaxy-requirement keys,
not field attributes, so a `- src: X` dependency carries a `src` param that
`- role: X` does not, and the two are different invocations. krikri reserved
`src:`/`scm:` out of the entry's vars bag and out of the dedup key
altogether, so both edges looked identical.

**Fixture.** `roles/naftulikay.base/` is the real role's `tasks/main.yml` and
`defaults/main.yml` verbatim (two `set_fact` tasks - exactly the block real
ran twice, and the only part of the graph that does not mutate the host).
The two declaring roles keep their real `meta/main.yml` and have no tasks:
`naftulikay.vagrant-base`'s own tasks install packages/update caches and
`naftulikay.time`'s configure and start a time service, so those are
dropped - the divergence is in the dependency graph, not in their task YAML.
