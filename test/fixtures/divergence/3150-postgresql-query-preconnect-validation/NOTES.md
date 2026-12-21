# 3150 - postgresql_query pre-connection body validation

- Issue: https://github.com/weirdbricks/krikri/issues/3150

## What diverged

`community.postgresql.postgresql_query` checks the `query` value's type
("query argument must be of type string or list"), applies `trust_input`
screening to `session_role`, and rejects `autocommit` together with check
mode before `ensure_required_libs()`/`get_conn_params()`/`connect_to_db()`.
krikri skipped the type/trust_input checks and instead failed on its psycopg2
gate or a connection attempt. It also attached the default-database warning
to these module-body failures even though real never reaches
`get_conn_params()` (the warning is only emitted there).

## What this case pins

All four tasks fail before any connection, so the transcript is host
independent and pins both the wording and the absence of a `warnings` key on
these early failures. Live query execution shapes (mogrified message text,
typed results, check mode rollback, SQL error wrapping, encoding) are covered
by `test/fixtures/divergence/3150-postgresql-query-live-shapes/task.yml` and
`test/integration/postgresql_live_test.cr`.
