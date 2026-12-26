# #3548 - lookup whose collection is not installed

- Issue: https://github.com/weirdbricks/krikri/issues/3548
- Task: `set_fact` whose value calls `lookup('k8s', cluster_info='api_groups')`
  (djzager.hello_world_k8s)
- Class: tier 1 behaviour (missing lookup plugin)

**What diverged.** On a controller without kubernetes.core, real ansible fails
the task with "The lookup plugin 'k8s' was not found.". krikri knew the name
from its captured collection tables and kept the `undefined` sentinel for it, so
the task succeeded and the fact held a wrong value. In a `when:` the message also
carried an extra "Error while evaluating conditional: " prefix.

**Fixture.** Whether `k8s` itself resolves depends on the host, so the tasks name
plugins no release of a captured collection ships; they take the same path.
`expected.out` and `exit_code.txt` were captured from real ansible-core 2.21.6
with `bin/krikri-capture-case`.
