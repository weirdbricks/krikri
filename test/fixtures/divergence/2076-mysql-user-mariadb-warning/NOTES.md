# #2076 - buluma.mysql: the MariaDB deprecation warning mysql_user emits

- Issue: https://github.com/weirdbricks/krikri/issues/2076
- Role: `buluma.mysql` (ubuntu), round `logs___1796026179`
- Class: output gap (missing line on a warming/cold handler)

**What diverged.** The role's `Set root password` handler (a `mysql_user`
create of `root`) runs on a MariaDB server. Real ansible's console carries

```
[WARNING]: MariaDB has been detected: its support will be dropped in 6.0.0.
For MariaDB automation, please use the ansible.mariadb collection instead.
```

and krikri's transcript stopped at the MySQLdb connector warning.

**Why.** `mysql_user.py` never calls `get_server_implementation` itself: its
`module_utils/user.py` does, from `user_add` and `user_mod`, and that helper
`module.warn()`s whenever `SELECT VERSION()` says MariaDB. `user_add` answers
its check-mode request before the ask, and `user_delete` (`state=absent`)
never reaches it, so only a create or an update warns. `plugins/mysql_user.cr`
never read the version, so the warning (and the registered result's
`warnings` list) was missing on both paths.

**Fixture.** The role's handler YAML, with the password made literal and the
connection pointed at `serve_maria.py` - one MariaDB-shaped session on a UNIX
socket that answers exactly what a password-creating `mysql_user` run asks
(`SELECT VERSION()`, the `count(*)` existence probe, the
`mysql_native_password` hash query, and `CREATE USER`). The corpus has no
MariaDB server and a fixed TCP port would collide across parallel shards; like
1863's `serve_once.py` the socket lives at a short `/tmp` path (AF_UNIX caps
the whole path at 108 bytes) and the playbook reads the path back out of the
scratch tree, which keeps it out of the transcript. Both engines dial the same
fake: real ansible through PyMySQL's text protocol, krikri through its own
prepared-statement client.

The task is `no_log`-free here because the warning is what the case pins; the
role's own handler adds `no_log: true`, which hides the task line but not the
warning.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 (ansible.mysql 5.2.0); the `warnings`-list half is pinned
in-process by `test/integration/mysql_result_shape_test.cr`'s "mysql_user
MariaDB deprecation warning" specs, which need a live MariaDB on the
`scripts/db_tests.sh` conventions.
