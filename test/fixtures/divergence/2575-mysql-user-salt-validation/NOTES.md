# 2575 - mysql_user salt validation never ran

- Issue: https://github.com/weirdbricks/krikri/issues/2575
- Module: `ansible.mysql.mysql_user` (ansible.mysql 5.2.0,
  ansible-core 2.21.6)

## What diverged

mysql_user.py checks `salt:` in its `main()` after the driver-import gate and
before connecting:

```
salt requires plugin_auth_string
salt must be 20 characters long
salt requires caching_sha2_password or sha256_password plugin
```

only when Python's `if salt:` is true (an empty salt is not a salt).
`plugins/mysql_user.cr` kept the salt in an ivar that was assigned after the
validation call, so `validate_salt` always saw `nil` and the checks were dead
code: an invalid salt fell through to the connection attempt (with a live
server, to a later server-side error) where real fails first.

Live-verified that a valid salt still goes through the normal create/update
path and that an empty salt connects.

## What this case pins

Every task dials `127.0.0.1:33399` (nothing listening): the three invalid
salts pin real's own messages, the empty salt and valid salt pin the
connection-failure wrapper.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case` (never from krikri).
