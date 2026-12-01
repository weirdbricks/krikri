# #2169 - postgresql_privs validates privilege names only AFTER it connects

- Issue: https://github.com/weirdbricks/krikri/issues/2169
- Playbook: krikri-playbook-generator `000020-multi-postgresql_privs-chaos.yml`
  ("Postgresql_privs #20.0"), kpg class `postgresql_privs: check mode,
  chaos` (`Jinja on t0:state`, `Hallucinate on t1:namespaces`, `Typo on
  t1:path`, ...)
- Class: output text - the task fails on both engines, with a different
  failure: real reports the connection, krikri reported the privilege name

**What diverged.** The generated task asks for `privs: dfrbzt` - not a
privilege name at all - against a server that is not running. Real printed

```
[ERROR]: Task failed: Module failed: unable to connect to database: connection to server on socket ".../PGSQL.5432" failed: No such file or directory
```

while krikri printed

```
[ERROR]: Task failed: Module failed: unknown database privilege: "DFRBZT"
```

**Why krikri had it wrong.** community.postgresql's `main()` checks only
its argument specs before it connects - `schema`, `objs`, `privs`
*presence* (and that `type: group` takes no privs) - and then builds its
`Connection` before it does anything with the privilege names.
`privs` is checked against the module's global `VALID_PRIVS` frozenset
only after that connection is open (and after `SET ROLE`), with the
message `Invalid privileges specified: %s` over
`privs.difference(VALID_PRIVS)`. `target_roles:` outside
`type: default_privs` is likewise not an error at all: real only warns
(`"target_roles" will be ignored Argument "type: default_privs" is
required for usage of "target_roles".`) after the connection, and then
ignores it. krikri did both in `resolve_params!`, before opening the
connection, so on a host with no server the wrong failure was reported.

**Fix.** `plugins/postgresql_privs.cr` keeps real's *pre*-connection
checks pre-connection (the order this file's own validation spec pins
since #1750) but only *expands* `ALL`/`ALL PRIVILEGES` there
(`PluginHelpers::PostgresqlAcl.expand_privs`, which no longer validates
per type); the names themselves are checked against Ansible's global
`VALID_PRIVS` inside the connection block, with real's wording (a
type-invalid but globally valid name like `privs: SELECT` with
`type: database` is still refused later, as before). `target_roles:`
outside `default_privs` now rides the finished result as a `warnings`
entry instead of failing the task.

Live-verified against ansible-core 2.21.6 + community.postgresql 4.2.0
on a throwaway PostgreSQL 17 (podman): the frozenset message, the
`target_roles` warning text, and that both appear only once a server is
reachable.

**Fixture.** The failing task is copied verbatim, with only what
localhost requires: the play targets `localhost`, `delegate_to:
target2`/`delegate_facts:` are dropped, and `login_unix_socket` names a
directory that exists on no host (`/nonexistent-krikri/socket`) instead
of `/var/run/postgresql`, so the case cannot pick up a real local server
and produces the same connection failure everywhere. `expected.out` was
captured with `bin/krikri-capture-case` from real ansible-core 2.21.6 +
community.postgresql 4.2.0.
