# 2283 - adfinis-sygroup.icinga2_agent

Issue: https://github.com/weirdbricks/krikri/issues/2283
Role: `adfinis-sygroup.icinga2_agent` (ubuntu), round `logs___1796311735`

## What diverged

The role's `defaults/main.yml` holds one dict - `icinga2_agent_apt_deb822` -
whose `uris` and `suites` leaves read `ansible_distribution` and
`ansible_distribution_release`, and `tasks/installation.yml`'s Debian >= 13
task templates both leaves into one `deb822_repository` call.

Real ansible-core 2.21.6 templates a container member lazily, at the access
that reaches it, so that one task's two params are two templating
operations and each warns for its own leaf: `defaults/main.yml:19:11`
(`suites`) then `18:9` (`uris`, in the order ansible renders the args).

krikri printed the first param's block only. It renders a container whole the
first time the name resolves, which already emits the reached leaf's block
for the first param; the second param then reads the prepared value from the
resolver's cache and warned for nothing at all. The cached read now
re-emits for the fact-naming leaves the expression in progress subscripts
(`ExpressionReadPaths`), which prints the second block at the second param's
leaf, as real does.

## Fixture

`playbook.yml` runs the role with `defaults/main.yml` copied verbatim and
`tasks/main.yml` trimmed to the failing task. That task ships
`state: absent` instead of the role's `present` so the case leaves the host
alone (its args, and the two leaves they template, are untouched); the
Debian-specific `when:` is dropped, since it only decides whether the task
runs, not what it templates.
