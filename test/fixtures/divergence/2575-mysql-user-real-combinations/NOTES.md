# 2575 - mysql_user rejected task shapes real accepts

- Issue: https://github.com/weirdbricks/krikri/issues/2575
- Module: `ansible.mysql.mysql_user` (community.mysql redirects to it;
  ansible.mysql 5.2.0, ansible-core 2.21.6)

## What diverged

`plugins/mysql_user.cr` ran three validations no version of
ansible.mysql/community.mysql 5.2.0 has:

```
password and plugin are mutually exclusive
plugin_hash_string and plugin_auth_string are mutually exclusive
plugin is required when plugin_hash_string or plugin_auth_string is given
update_password must be 'always' or 'on_create', got '<value>'
```

Real's argument spec has exactly one mutually-exclusive pair
(`append_privs`/`subtract_privs`) and `update_password`'s choices are
`always`, `on_create`, `on_new_username`. Everything else is ordinary
module-body precedence: `user_add`'s auth clause takes password first, then
`plugin`+`plugin_hash_string`, then `plugin`+`plugin_auth_string`, then a bare
`plugin` (and ignores a hash/auth string with no plugin). A task real accepts
therefore failed in krikri before it even tried to connect.

Live-verified on MySQL 8.4 (`mysql:8.4 --mysql-native-password=ON`) and
MariaDB 11: each shape creates exactly the account real's precedence says,
and a refused port gets the connection-failure wrapper in both engines.

## What this case pins

Every task dials `127.0.0.1:33399` (nothing listening), so the transcript is
the real module's connection-failure wrapper for each shape - a rejected shape
would print one of the messages above instead. `env.txt` carries the PyMySQL
PYTHONPATH pin and `ANSIBLE_DEPRECATION_WARNINGS=False` for the same reasons
as `1962-mysql-connect-failure-message`.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case` (never from krikri).
