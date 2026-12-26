# #3554 - with_k8s: refused at load as an invalid task attribute

- Issue: https://github.com/weirdbricks/krikri/issues/3554
- Task: `debug` with `with_k8s: [cluster_info=api_groups]`
- Class: behaviour (playbook-load loop keyword vs unknown attribute)

**What diverged.** `PlaybookParser#registered_loop_lookup?` shared
`CollectionIndex.bare_lookup_resolves?`'s definite miss for `k8s`, so the
`with_k8s:` key was left unrewritten and Base attribute validation refused
the whole playbook at load (rc=4, "'with_k8s' is not a valid attribute for a
Task"). Real's lookup loader settles the builtin redirect and accepts
`with_k8s:` as a legacy lookup loop; execution then invokes the plugin and
fails the task with its own error (rc=2).

**Fixture.** Minimal `with_k8s:` repro over the pinned kubernetes.core 6.1.0
lookup plugin in `envcoll/`. `expected.out` and `exit_code.txt` were captured
from real ansible-core 2.21.6 with `bin/krikri-capture-case`.
