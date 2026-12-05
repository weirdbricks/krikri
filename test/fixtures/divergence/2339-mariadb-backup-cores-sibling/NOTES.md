# #2339 - ansibleguy.infra_mariadb prints an extra INJECT_FACTS_AS_VARS block

Issue: https://github.com/weirdbricks/krikri/issues/2339

Role: `ansibleguy.infra_mariadb` (round round29940395), failing task
`MariaDB | Creating directories` (`tasks/debian/main.yml:35`), whose loop item
renders `MARIADB_CONFIG`. That role default is
`default_mariadb | combine(mariadb, recursive=true)`, and the operand's
`backup.compression_cores` leaf reads `ansible_processor_cores`.

Real ansible hands the filter the operand untouched and renders nothing of it:
the task fails on the undefined `mariadb` before any leaf is templated, and
even when the merge succeeds it renders only the members the template actually
accesses (one level of a container some filter materializes). krikri renders
every leaf of a container it resolves, so it ran the fact-bearing leaf and
printed the deprecation block, Origin'd at that leaf's defaults line.

krikri must therefore stay silent for a container member no access reaches,
both when the member belongs to the expression's own container and when the
container is a filter operand inside another variable's template (see
`VarSubstitutor#unreached_container_leaf?` / `#current_leaf_unreached?`).
