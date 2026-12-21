# 3149 - postgresql_db pre-connection validation and rename warning

- Issue: https://github.com/weirdbricks/krikri/issues/3149

## What diverged

`community.postgresql.postgresql_db` accepts `state: rename` (deprecated in
community.postgresql 4.2.0) and runs its target/maintenance_db checks and
rename deprecation warning before any connection. krikri rejected `rename`
as an invalid state, so every task using it failed with
`value of state must be one of: absent, dump, present, restore, got: rename`
and never emitted the deprecation warnings real prints.

With `trust_input: false`, real runs `check_input()` on the database options
before connecting and fails with
`Passed input '...' is potentially dangerous`; krikri ignored `trust_input`
and attempted a connection instead.

## What this case pins

All tasks are rejected before the PostgreSQL connection attempt, so the
transcript is host independent. The live/server-dependent rename/dump/restore
behaviors are covered by
`test/fixtures/divergence/3149-postgresql-db-live-shapes/task.yml` and
`test/integration/postgresql_live_test.cr`.
