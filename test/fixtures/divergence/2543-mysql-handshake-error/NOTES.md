# 2543 - a login the server rejects is a connection failure, not a query error

- Issue: https://github.com/weirdbricks/krikri/issues/2543 (the same root
  cause is filed as #2573, #2564, #2575 and #2578)

## What diverged

The five mysql_* coverage issues came from one kpg divergence signature
(`40aa41f4b1b5`, filed as #1291), and that signature is harness noise: the 19
rows behind it differed only in kpg's own `Warning: Permanently added
'[127.90.1.x]:2422'` line, which kpg's mask table already covers - the stats
db's later runs report these modules byte-identical. Reviewing the modules against a real server at 0.9.3671
still turned up a shared output gap of their own: a server error raised while
the connection is being established was reported in krikri's generic
`MySQL error: ...` statement shape, where real reports the module's
connection-failure fail_json.

Real's `mysql_connect()` is one call, so every driver exception it raises -
a wrong password, a `login_db` that does not exist - reaches the module's
`except mysql_driver.Error` clause. PyMySQL's exception renders as
`(errno, "message")`, so real prints:

```
unable to connect to database, check login_user and login_password are correct
or <WORK>/home/.my.cnf has the credentials. Exception message: (1045, "Access
denied for user 'kpguser'@'localhost' (using password: YES)")
```

while krikri's driver raises the same `MySql::Connection::PacketError` for a
rejected handshake as it does mid-session, and every plugin only rescued
`DB::ConnectionRefused` as a connect failure. `mysql_info` also never handed
`login_db` to the connection at all, so an unknown database made it succeed
where real refuses the login.

## The fix

- `MysqlConnection.open` replaces `DB.open` in the five plugins. crystal-db's
  pool dials its first connection while the pool is built, so a handshake
  rejection surfaces there and is marked `ConnectFailure`.
- `DbErrors.pymysql_error` reconstructs the `(errno, "message")` form from the
  server's own message text - the vendored driver drops the errno, the same
  limit `mysql_user`'s privilege/auth statements already worked around.
- Each plugin routes `ConnectFailure` through its own connection wrapper
  (mysql_info's names the connector; mysql_db/mysql_variables keep their
  option-file branch), and `mysql_info` now passes `login_db` to the connect.

## What this case pins

Four of the five modules in one transcript, no `config_file` given so both
wrapper shapes appear: mysql_db and mysql_variables take their
`os.path.exists(config_file)` branch ("unable to find ..."), mysql_query and
mysql_user blame the credentials. mysql_info is covered by
`test/unit/mysql_handshake_failure_test.cr` instead: its wrapper names the
connector version the target's Python has, which a recording would pin to this
box's PyMySQL (same reasoning as 1961).

`serve_reject.py` answers the handshake response with ERR 1045 on a UNIX
socket, so both engines see a login the server refuses without needing a real
MySQL in the corpus. `env.txt` carries the same two overrides as 2076.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case` (never from krikri).
