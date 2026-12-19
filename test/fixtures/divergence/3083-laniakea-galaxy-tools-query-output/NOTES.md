# 3083 - laniakea.galaxy_tools: registered result leaked `_connection_failure`

- Issue: https://github.com/weirdbricks/krikri/issues/3083
- Role: laniakea.galaxy_tools (ubuntu), round 1797659700
- Class: tier 1 output (extra key in the registered result)

## What diverged

`tasks/create_bootstrap_user.yml`'s `Query database for user API_KEY` task
fails at the become stage because the target has no `postgres` user. The
following `Check query output` task dumps the registered `result`; Ansible's
dump has `changed`/`exception`/`failed`/`msg`, while krikri's carried an
extra `_connection_failure: true` key.

## Why

`_connection_failure` is krikri's own transport marker, kept on the live
result so `failed_when:` cannot reinterpret a failure no module produced.
The exported form handed to `register:` and `ansible_failed_result` stripped
only `_ansible_*` keys, so the marker survived into the variable.

## Fixture

`expected.out` is `bin/krikri-capture-case`'s capture from ansible-core 2.21.6.
The inventory names the invoking user in `ansible_admin_users` so the local
connection fails the become task before sudo for the round's
`_fixup_perms2` ownership reason.
