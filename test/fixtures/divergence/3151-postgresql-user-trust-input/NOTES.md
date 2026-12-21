# 3151 - postgresql_user trust_input screening

- Issue: https://github.com/weirdbricks/krikri/issues/3151

## What diverged

With `trust_input: false`, community.postgresql.postgresql_user calls
`check_input()` on the user/password/expires/role_attr_flags/comment/
session_role/configuration options before `ensure_required_libs()` and the
connect attempt. krikri ignored `trust_input` and attempted a connection
instead. The real module passes `comment` twice in its argument list, so a
dangerous comment appears twice in the joined message, and configuration
dictionary keys are screened before their values.

## What this case pins

All tasks fail before any connection, so the transcript is host independent.
Live user state shapes (role_attr_flags ordering, password verifier
idempotency, comment/configuration/expires/conn_limit/fail_on_user/PUBLIC)
are covered by
`test/fixtures/divergence/3151-postgresql-user-live-shapes/task.yml` and
`test/integration/postgresql_live_test.cr`.
