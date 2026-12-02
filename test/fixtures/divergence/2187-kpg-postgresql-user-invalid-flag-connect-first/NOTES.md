# #2187 - postgresql_user validates role_attr_flags only AFTER it connects

- Issue: https://github.com/weirdbricks/krikri/issues/2187
- Playbook: krikri-playbook-generator `000031-multi-add_host-chaos.yml`
  ("Postgresql_user #31.1"), kpg class `postgresql_user: check mode,
  chaos` (`WrongType on t1:login_user`, `Jinja on
  t1:reset_unspecified_configuration`, `Hallucinate on t1:expires`)
- Class: output text - the task fails on both engines, with a different
  failure: real reports the connection, krikri reported the role attribute
  flag. (Previously filed as #2169, which fixed the same ordering bug in
  `postgresql_privs`; `postgresql_user` still had it.)

**What diverged.** The generated task passes `role_attr_flags: nooqsd` -
not a role attribute at all - against a server that is not running. Real
printed

```
[ERROR]: Task failed: Module failed: unable to connect to database: connection to server on socket ".../PGSQL.5432" failed: No such file or directory
```

while krikri printed

```
[ERROR]: Task failed: Module failed: Plugin execution failed: unknown role attribute flag: "nooqsd"
```

**Why krikri had it wrong.** community.postgresql's `main()` checks only
its argument specs before it connects; `role_attr_flags` is parsed by
`parse_role_attrs` after `ensure_required_libs`, `connect_to_db` and
`get_server_version`, and its failure is real's `InvalidFlagsError`
message (`Invalid role_attr_flags specified: %s`, the upper-cased
spellings that are not in the module's valid-flag whitelist - which holds
both `LOGIN` and `NOLOGIN`, so the `NO`-prefixed form is echoed back).
krikri parsed (and raised on) the flags before opening the connection, so
on a host with no server the wrong failure was reported.

**Fix.** `plugins/postgresql_user.cr` parses `role_attr_flags` inside the
connection block, before the `pg_roles` lookup (real's own order), and
turns an invalid flag into real's `fail_json` shape (`failed`/`msg`, with
the `exception: "(traceback unavailable)"` key the controller backfills)
instead of an engine-internal crash. `PostgresqlRoleFlags.parse` now
raises `InvalidFlagsError` carrying the rejected spellings, with real's
wording.

Live-verified against ansible-core 2.21.6 + community.postgresql 4.2.0
on a throwaway PostgreSQL 17 (podman): with a reachable server and
`role_attr_flags: nooqsd`, both engines register
`{"changed": false, "exception": "(traceback unavailable)", "failed":
true, "msg": "Invalid role_attr_flags specified: NOOQSD"}`; with no
server, both report only the connection failure.

**Fixture.** The failing task is copied verbatim, with only what
localhost requires: the play targets `localhost`, `delegate_to:
target2`/`delegate_facts:` are dropped, the `when:` that depended on the
previous play's register is dropped, and `login_unix_socket` names a
directory that exists on no host (`/nonexistent-krikri/socket`) so the
case cannot pick up a real local server and produces the same connection
failure everywhere. `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6 +
community.postgresql 4.2.0.
