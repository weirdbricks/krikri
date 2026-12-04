# #2311 - an anchored `when:` list clause dropped the whole error chain

- Issue: https://github.com/weirdbricks/krikri/issues/2311
- Role: `tecnativa.docker` (ubuntu host, round `logs___1796359258`, round29939322)
- Class: output gap (missing `[ERROR]:` chain for a failing conditional)

**What diverged.** `tasks/swarm/present.yml`'s `init a new docker swarm`
task carries a two-item `when:` list whose second item is YAML-anchored so
the role can reuse the condition (`- &first inventory_hostname ==
docker_swarm_manager_hosts|first`, with `docker_swarm_manager_hosts` empty on
a fresh host, so `first` raises "No first item, sequence was empty"). Real
ansible-core 2.21.6 prints the whole `[ERROR]:` block - the `Task failed.`
origin at the task's `- name:` line and a `<<< caused by >>>` stanza whose
Origin points at the anchored clause's own line, column 11 (the `&first`
token) - then the fatal line. krikri printed only the fatal line (911 B vs
253 B in the round's `compare_cold.diff`), because the locator that finds the
failing clause's source line compared the raw item text (`&first
inventory_hostname == ...`) against the parsed clause (no anchor prefix),
found no match, and dropped the block.

**Fixture.** The role's `tasks/swarm/present.yml` leading tasks (the
cluster-count assert and the failing `init a new docker swarm`) are copied
verbatim, anchor included, with the role's defaults the task reads supplied
as play vars. Nothing executes: the `when:` raises before the command's
arguments are templated.

**Fix.** `locate_conditional_origin` strips YAML node properties (anchor or
tag) before matching a folded list item or a multi-line plain scalar, so the
clause still matches its source line; the reported column stays at the
anchor token, which is where real pins it.
