# #2246 - mrlesmithjr.influxdb's subdir FQCN is refused at include load

- Issue: https://github.com/weirdbricks/krikri/issues/2246
- Role: `mrlesmithjr.influxdb` (rocky host, round `logs___1796237008`,
  round29937372)
- Class: check-mode behavioural bug - exit code and block count differ
  (ansible rc=4 with no PLAY RECAP, krikri rc=2 with the include's tasks run)

**What diverged.** The role's `tasks/main.yml` dynamically includes
`config_db.yml`, whose `config_db | Creating InfluxDB(s)` task spells
`community.general.database.influxdb.influxdb_database`. An FQCR's dotted
resource is plugin-type SUBDIR segments plus a resource, so real's loader
imports `ansible_collections.community.general.plugins.modules.database.
influxdb` as a package and looks `influxdb_database` up beside it. The
installed community.general ships that module flat
(`plugins/modules/influxdb_database.py`) with no `database/` subdir, so the
import finds nothing and real refuses the WHOLE playbook the moment the
include's file is parsed: rc=4, no `included:` line, no PLAY RECAP, none of
the file's tasks run.

krikri read the dotted name as an unimplemented module and ran the include
instead, so `config_db | Installing Python Modules` reported changed and the
run went on to fail at the service task - two extra blocks and a full recap
where real printed one stderr block.

**Fixture.** `roles/mrlesmithjr.influxdb/tasks/config_db.yml` is the role's
file verbatim from the Galaxy install; `tasks/main.yml` keeps only the
databases include (the role's earlier steps need a real host) and
`defaults/main.yml` carries the one default that include gates on
(`influxdb_config_databases: true`). `flags.txt` replays the round's
`--check`. `expected.out` was captured from real ansible-core 2.21.6 by
`bin/krikri-capture-case`.

**Fix.** The parser refuses an FQCR with subdir segments (four or more dotted
parts) whose captured collection tree has no such package path - the same
definitive miss as a missing module file, verified against 2.21.6 for
`community.general.bogus_subdir.locale_gen` and the influxdb name while
`community.general.locale_gen.locale_gen` still resolves and runs. A
playbook-adjacent `collections/ansible_collections` tree still escapes the
refusal, since it is play input real's loader searches too.

Replayed in-process by
`test/integration/divergence_cases/2246-influxdb-subdir-fqcr-unresolvable.cr`.
