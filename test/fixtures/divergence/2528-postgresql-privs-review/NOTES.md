# #2528 - postgresql_privs review (33.3% divergent share)

- Issue: https://github.com/weirdbricks/krikri/issues/2528
- Class: output text - argument-validation failures and their order

**What diverged.** A differential review of krikri's postgresql_privs
against community.postgresql 4.2.0 on ansible-core 2.21.6 found the
pre-connection validation order wrong: a task omitting both required
arguments failed with krikri's own "roles is required" instead of
Ansible's "missing required arguments: login_db, roles", and a bogus
type beat the missing-required check. Related divergences fixed with
it (implicit-role handling, fail_on_role warnings, whitespace in
comma lists, alias precedence, server-error wording, changed
detection) are covered by the live specs in
test/integration/postgresql_privs_live_test.cr, which need a real
server and so cannot live in this corpus; the in-process half of the
review - required-argument order and the connection-before-privs
check - is pinned here.

**What the playbook pins.** Three failing tasks whose messages real
reports in order: the missing-required set, the connection failure
ahead of the bogus privilege name, and the schema/type rejection.
