# 2543 - mysql_db's pre-connect gates worded and ordered like real's

- Issue: https://github.com/weirdbricks/krikri/issues/2543 (mysql_db
  coverage review, 15.8% divergent share in kpg-playbook discovery)

## What diverged

`ansible.mysql.mysql_db` (5.2.0) fails four task shapes before
`mysql_connect` is ever called; krikri returned its own wording or
sailed past the gate to the server:

- `state: dump|import` without `target:` - real:
  `with state=<state> target is required`; krikri invented
  `target is required when state is dump or import`.
- `name: all` outside dump/import - real:
  `name is not allowed to equal 'all' unless state equals import, or dump.`;
  krikri happily created a database literally named `all`.
- an exactly-empty `ignore_tables` element - real:
  `Name of ignored table cannot be empty` (mysql_db.py:679-681, before
  the chdir); krikri silently dropped empty elements.
- database names are never stripped: real strips every name
  (mysql_db.py:658), so `name: " foo "` looks up/creates/reports `foo`;
  krikri kept the padding. The comma-joined list wire (`[foo, bar]`
  reaches the plugin as `foo,bar`) was likewise taken as one name, and
  the dump/import CLI got the raw task text instead of real's
  `' '.join(db)`.

## The fix

`plugins/mysql_db.cr`: the ignore_tables walk sits after the
login_port range check and before the chdir (real's order); the
multiple-import, target and `all` gates form `state_target_failure`
after the chdir, before the connect - matching mysql_db.py:666-715.
`normalize_db_list` comma-splits the list wire (a templated list
still arrives as JSON) and strips every name; dump/import hand the
CLI the stripped space-joined name. The in-process half (gate order,
no connector warning, the stripped walk against a fake server) is
`test/unit/mysql_db_preconnect_gates_test.cr`.

## What this case pins

Four tasks, each failing at its own gate against a dead port - any
task slipping past its gate would print the connection-failure
wrapper instead. `expected.out` is real ansible-core 2.21.6's
transcript, captured with `bin/krikri-capture-case` (never from
krikri).
