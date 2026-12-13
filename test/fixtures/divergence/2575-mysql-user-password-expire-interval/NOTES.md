# 2575 - mysql_user password_expire_interval bound

- Issue: https://github.com/weirdbricks/krikri/issues/2575
- Module: `ansible.mysql.mysql_user` (ansible.mysql 5.2.0,
  ansible-core 2.21.6)

## What diverged

mysql_user.py checks, after the driver gate and before `salt:`/connecting:

```python
if password_expire_interval and password_expire_interval < 1:
    module.fail_json(msg="password_expire_interval value \
                         should be positive number")
```

The backslash-continuation leaves the next line's indentation inside the
string, and AnsibleModule.fail_json's `remove_values` then censors every
provided no_log value in the message - so `password_expire: interval` masks
its own value in the option name. krikri had no such check (it connected) and
a parsed `0` is falsy in real, so it skips the bound entirely.

Live-verified on MySQL 8.4: the negative values fail before connecting, `0`
connects.

## What this case pins

The first task carries the censored message, the second the uncensored one
(no `interval` among the provided no_log values), and the third the
connection-failure wrapper for a zero interval. `127.0.0.1:33399` has nothing
listening.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case` (never from krikri).
