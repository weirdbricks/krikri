# 2575 - mysql_user review: live-server findings

- Issue: https://github.com/weirdbricks/krikri/issues/2575
- Module: `ansible.mysql.mysql_user` (community.mysql redirects to it;
  ansible.mysql 5.2.0, ansible-core 2.21.6, PyMySQL 2.2.8)
- Servers used: throwaway `mysql:8.4` with `--mysql-native-password=ON` and
  `mariadb:11` (the same containers `scripts/db_tests.sh` starts, on
  33316/33317 during the review).

The in-process corpus cases under `test/fixtures/divergence/` pin the
pre-connection defects this review fixed (`2575-mysql-user-real-combinations`,
`2575-mysql-user-priv-type`, `2575-mysql-user-salt-validation`,
`2575-mysql-user-password-expire-interval`). The rows added to `cases.txt`
cover the shapes that only a live server can show.

## Fixed and live-verified (pinned in-process by
`test/integration/mysql_user_shape_gaps_test.cr`)

- **dict `priv:`** - mysql_user.py converts a mapping to
  `db.table:PRIV/...` before connecting; krikri passed the JSON text through
  and failed with a 1064 GRANT error.
- **`host_all: true` on a missing account** - real fails with
  `host_all parameter cannot be used when adding a user`; krikri created one
  account at `host:`.
- **`encrypted:`** - real stores the given hash verbatim (`IDENTIFIED WITH
  mysql_native_password AS <hash>` on modern MySQL, `IDENTIFIED BY PASSWORD`
  on MariaDB/MySQL<8) and compares it as-is, applying its own `is_hash` check
  on the update path. krikri hashed the hash: the account landed on a
  different password, and every warm run re-ALTERed. The create path's
  invalid hash reaches the server: MySQL 8.4 answers 1827 ("The password
  hash doesn't have the expected format."), MariaDB 11 answers 1372
  ("Password hash should be a 41-digit hexadecimal number") - the latter was
  added to `DbErrors.pymysql_error` (and its Python repr quoting now picks
  single quotes for messages without an apostrophe, matching pymysql's
  `str(args)`).
- **`update_password: on_new_username`** - accepted now (real's argument spec
  choices include it; krikri rejected it before connecting). On create, real
  reuses the only existing host row's plugin/authentication_string, warns
  when several differing rows exist, and reports `password_changed: false`
  when it reused; all three shapes verified identical.
- **check-mode password/plugin changes** - real sets `password_changed=True`
  before its check-mode gate, so a check-mode ALTER reports
  `changed: true, msg: "Password updated", password_changed: true`; krikri
  reported `password_changed: false`.
- **version gates on the auth clause** - real's
  `implementations/*/user.py` decide `IDENTIFIED BY` vs
  `IDENTIFIED ... AS <hash>` (`use_old_user_mgmt`, native-password support at
  MySQL 9.7); the plugin now mirrors those, decided from `SELECT VERSION()`
  the way real does. On MySQL 8.4 and MariaDB 11 the taken branch and the
  resulting `authentication_string` are identical.

## Still unimplemented (recorded in `cases.txt`)

- `attributes:`, `tls_requires:`, `locked:`, `resource_limits:`,
  `password_expire:`'s effect (the `password_expire_interval` bound is
  validated now, but the expiry itself is not stored).
  Live state comparison on MySQL 8.4 after a create:
  real `account_locked=Y, max_questions=10, ssl_type=X509,
  password_lifetime=0` plus `{"foo": "bar"}` in
  `information_schema.user_attributes`; krikri `N, 0, '', NULL` and no
  attribute row.
- `subtract_privs:` - real revokes the intersection of requested and current
  grants and reports
  `Privileges updated: granted [], revoked ['SELECT']`; krikri's
  replace-style diff reports unchanged.
- `session_vars:` / `sql_log_bin: false` - real executes the SET SESSION /
  SET SQL_LOG_BIN on the connection (an unknown var fails the task with
  `Failed to execute SET SESSION ...: (1193, "Unknown system variable ...")`);
  krikri ignores them and proceeds.
- `force_context:` and `check_implicit_admin:` are also ignored by the
  plugin. Their effect is connection/binlog-filter scoped and was not
  exercised against a specially provisioned server in this review, so no
  divergence is claimed here.

## Reproduce

```bash
podman run -d --name krikri-2575-mysql -e MYSQL_ROOT_PASSWORD=krikri \
  -p 127.0.0.1:33316:3306 docker.io/library/mysql:8.4 --mysql-native-password=ON
podman run -d --name krikri-2575-mariadb -e MARIADB_ROOT_PASSWORD=krikri \
  -p 127.0.0.1:33317:3306 docker.io/library/mariadb:11
```

Then run the same playbook through `ansible-playbook -i <local inventory>`
and `bin/krikri-playbook` against `login_host: 127.0.0.1`,
`login_port: 33316` (or 33317) as root/krikri. The live spec file uses the
standard `scripts/db_tests.sh` ports (33306/33307/33308) and skips servers
that are not listening.
