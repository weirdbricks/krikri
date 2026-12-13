# #2329 - a role-shipped `library/` module must not emit the collection redirect's deprecation

- Issue: https://github.com/weirdbricks/krikri/issues/2329
- Role: `webplates.xtrabackup` (rocky host, round `logs___1796395931`,
  round29939993)
- Class: output gap - krikri printed an extra `[DEPRECATION WARNING]` block

**What diverged.** The role ships `library/mysql_user.py` (a copy of the old
community `mysql_user` module) and its `tasks/mysql_user.yml` writes the task
with the BARE name:

```yaml
- name: Create a MySQL backup user
  mysql_user:
    name: "{{ xtrabackup_mysql_user_name }}"
    host: localhost
    password: "{{ xtrabackup_mysql_user_password }}"
    state: present
```

Real ansible-playbook printed no deprecation for it. krikri printed
`community.mysql.mysql_user has been deprecated. Use ansible.mysql.mysql_user
instead. ...` with an `Origin: <unknown>` block (and the one-time "Deprecation
warnings can be disabled" hint), growing the PLAY RECAP block by 234 B.

**Why real is silent.** Ansible's loader resolves a bare module name against
its module path - the role's own `library/` first - before it consults any
collection routing, so `mysql_user:` binds the role's local FILE plugin
(`ansible.legacy.mysql_user`) and `community.mysql`'s meta/runtime.yml
redirect is never read. Live-verified vs ansible-core 2.21.6: with
`library/mysql_user.py` present the same task prints nothing, without it the
redirect warning appears. An as-written FQCN (`community.mysql.mysql_user:`)
bypasses the legacy path and keeps warning either way.

**Fixture.** The role's own `tasks/main.yml` trimmed to its
`import_tasks: mysql_user.yml` and the gate the role defaults it to
(`xtrabackup_create_mysql_user: false`), plus `tasks/mysql_user.yml` trimmed to
the one failing task and the role's real `library/mysql_user.py`. The gate is
why the task never ran in the round either: the wrong output was the
task-load-time warning alone, so nothing about executing the module is pinned
here.

**Fix.** Both places that emit a redirect's load-time deprecation - the
console block in `parse_task` and the result's `deprecations` entry - now skip
it for a bare name a role's/playbook's `library/` serves, which is the same
shadow that already keeps a collection tombstone from refusing such a name.
