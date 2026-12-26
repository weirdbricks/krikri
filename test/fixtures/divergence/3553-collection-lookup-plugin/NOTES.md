# #3553 - collection lookup plugins degraded to the literal "undefined"

- Issue: https://github.com/weirdbricks/krikri/issues/3553
- Task: `set_fact` whose value calls `lookup('kubernetes.core.k8s', cluster_info='api_groups')`
- Class: tier 1 behaviour (lookup plugin execution)

**What diverged.** krikri's lookup source search only visited
role/playbook/configured `lookup_plugins/` directories, never
`ansible_collections/<ns>/<coll>/plugins/lookup/`; the plugin was neither
loaded nor executed, and the hand-rolled dispatch fell through to its literal
`undefined` sentinel (rc=0, task ok), while the krikri-jinja engine reported
`The lookup plugin 'kubernetes.core.k8s' was not found.` Real ansible resolves
an FQCN directly (and a bare name such as `dig`/`k8s` through the builtin
lookup redirect table), imports the plugin, and runs it.

**Fixture.** The issue's minimal repro over the pinned kubernetes.core 6.1.0
lookup plugin shipped in `envcoll/` (`env.txt` puts it on
`ANSIBLE_COLLECTIONS_PATH`): with no Kubernetes Python client on the
controller the plugin's own `run()` raises `Requires the Kubernetes Python
client. Try \`pip install kubernetes\`. Detail: No module named 'kubernetes'`,
which fails the task at argument finalization. `expected.out` is real
ansible-core 2.21.6, captured with `bin/krikri-capture-case`
(`PYTHONWARNINGS=ignore` silences the unrelated CryptographyDeprecationWarning
from the interpreter's ansible import chain; `PYTHONPATH` pins the pinned
ansible-core's site-packages on the replay's controller python too, the same
way 2063/2262 do, so the collection import's deprecation block matches).
