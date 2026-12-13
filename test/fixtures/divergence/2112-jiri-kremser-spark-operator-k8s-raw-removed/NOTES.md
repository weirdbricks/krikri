# #2112 - jiri_kremser.spark_operator: bare `k8s_raw:` is a removed module

- Issue: https://github.com/weirdbricks/krikri/issues/2112
- Role: `jiri_kremser.spark_operator` (ubuntu, round `round29934570`)
- Class: behavioural bug - exit code, message and Origin differ

**What diverged.** `tasks/main.yml` line 14 runs `k8s_raw:` (bare). Real
resolves the bare name through `ansible_builtin_runtime.yml`'s redirect onto
`kubernetes.core.k8s_raw`, whose `meta/runtime.yml` tombstones it, so
ansible-playbook refuses the WHOLE playbook at load: rc=1, no play output at
all, the collection's removal message plus that task's Origin block.

krikri had no tombstone for the FQCN, so it ran the play: the role's earlier
`pip: name=openshift extra_args=--user` failed under PEP 668's
externally-managed-environment, and krikri reported that failure with its own
Origin and rc=2 instead of real's load-time refusal.

**Fixture.** The role's `tasks/main.yml` verbatim up to and including the
`k8s_raw` task (the role's later blocks never run). `envcoll/` carries the
pinned kubernetes.core 6.1.0 `MANIFEST.json` + `meta/runtime.yml`, which is
what real needs on the controller to reach the tombstone.
