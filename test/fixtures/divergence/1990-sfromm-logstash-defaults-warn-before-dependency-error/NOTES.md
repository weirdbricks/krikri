# #1990 - a declaring role's defaults warnings are lost behind its dependency's load error

- Issue: https://github.com/weirdbricks/krikri/issues/1990
- Role: `sfromm.logstash` (ubuntu host, round `logs___1795896306`, round29931675)
- Class: output gap - the output text differs from ansible's

**What diverged.** The role's `defaults/main.yml` carries five duplicate
mapping keys (`512`, `513`, `514`, `2010`, `2121`), so real ansible prints
five `[WARNING]: Found duplicate mapping key ...` blocks (1520 bytes) while
loading the role, and only then hits a fatal load error: its meta dependency
`sfromm.elasticsearch` ships `tasks/main.yml:5 - include: setup-redhat.yml`,
the removed bare `include:`, which refuses the whole playbook.

krikri printed the same `[ERROR]` and Origin block but none of the warnings
(346 bytes). Its role loader loaded a role's meta dependencies BEFORE the
declaring role's own vars/defaults, so the dependency's task-parse error
aborted the run before the defaults file was ever parsed. Real
`Role._load_role_data` reads `_role_vars`, then `_default_vars`, then
meta/main.yml's dependencies (recursing into the same order), and only then
its own tasks/handlers, so the warnings always precede a dependency's error.

**Fixture.** Both roles are copied verbatim from their Galaxy installs
(sfromm.logstash and its sfromm.elasticsearch meta dependency); only the play
is adapted to localhost. `expected.out` was captured from real ansible-core
2.21.6 by `bin/krikri-capture-case`.

**Fix.** `RoleLoader.load_role` now loads the declaring role's own vars/ then
defaults/ before `load_meta_dependencies`, matching real's load order; the
dependency defaults still merge under the role's own.

Replayed in-process by
`test/integration/divergence_cases/1990-sfromm-logstash-defaults-warn-before-dependency-error.cr`.
