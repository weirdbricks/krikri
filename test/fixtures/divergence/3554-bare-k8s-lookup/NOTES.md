# #3554 - bare lookup redirected into a tree-less captured collection

- Issue: https://github.com/weirdbricks/krikri/issues/3554
- Task: `set_fact` whose value calls `lookup('k8s', cluster_info='api_groups')`
- Class: tier 1 behaviour (bare lookup resolution)

**What diverged.** `CollectionIndex.bare_lookup_resolves?` /
`lookup_chain_resolves?` returned a definite `false` for a bare name whose
`ansible_builtin_runtime.yml` lookup redirect (`k8s` ->
`kubernetes.core.k8s`) lands in a tree-less captured collection (routing and
version data only). The captured lookup inventory
(`CollectionRuntimeData.lookup_providers`) was never consulted, so the bare
resolver reported a miss; `with_k8s:` was refused at load and the hand-rolled
lookup dispatch raised "was not found". Real ansible resolves the redirect,
loads the installed collection plugin and runs it.

**Fixture.** The issue's minimal repro over the pinned kubernetes.core 6.1.0
lookup plugin shipped in `envcoll/` (`env.txt` puts it on
`ANSIBLE_COLLECTIONS_PATH`): with no Kubernetes Python client on the
controller the plugin's own `run()` raises the message pinned in
`expected.out`. `expected.out` and `exit_code.txt` were captured from real
ansible-core 2.21.6 with `bin/krikri-capture-case`.
