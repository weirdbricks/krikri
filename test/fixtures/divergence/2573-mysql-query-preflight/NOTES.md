# 2573 - mysql_query parameter conversion, TLS preflight and placeholder binding

- Issue: https://github.com/weirdbricks/krikri/issues/2573
- Module: `ansible.mysql.mysql_query` (community.mysql redirects to it;
  ansible.mysql 5.2.0, ansible-core 2.21.6, PyMySQL 2.2.8)
- Class: kpg `mysql_query` chaos playbooks (WrongType on `check_hostname`/
  `single_transaction`, Jinja'd `query`, hallucinated `session_vars`, and
  random `positional_args`/`named_args`)

## What diverged

Every task here goes to 127.0.0.1:33399, where nothing listens, so the
whole case runs without a server.

- `session_vars: {...}` was rejected by krikri's baked argument spec
  (`argument 'session_vars' is of type dict and we were unable to convert to
  list`). ansible.mysql 5.2.0 declares `session_vars=dict(type='dict')`; the
  `community.mysql.mysql_query` entry in `data/argspecs.json` had been
  hand-extended as a list of dicts (its dist-packages module predates the
  option), so no real task using it could reach the server.
- A bare-string `session_vars` reported `Elements value for option
  'session_vars' ...` instead of real's `argument 'session_vars' is of type
  str and we were unable to convert to dict: dictionary requested, could not
  parse JSON or key=value` - a consequence of the same wrong spec.
- `positional_args: 5` (or a comma string) failed with an invented
  `positional_args must be a list`; real's `check_type_list` turns an int/
  float into its one-element str list and comma-splits a string, then
  connects.
- `named_args: a=1` failed with `named_args must be a dict`; real's
  `check_type_dict` parses the `k=v` form.
- An empty `named_args: {}` / `positional_args: []` is Python-falsy in
  mysql_query.py, so real binds nothing; krikri interpolated the empty
  container and failed with a bare `'a'` (KeyError text) before connecting.
- A placeholder/argument mismatch (too few args, a missing named key) was
  reported as the bare Python error before connecting. PyMySQL interpolates
  inside `cursor.execute`, i.e. after `mysql_connect`, so real reaches the
  connection first and only reports the mismatch after it.
- Absent TLS material (`ca_cert`/`client_cert`+`client_key`) was reported as
  a refused connection. PyMySQL opens those files inside
  `Connection.__init__`, before the dial, so real reports the bare OSError
  text in its connection wrapper; a lone `client_key` is never opened.
- `login_password` occurrences inside the result (`executed_queries`,
  `query_result` strings, a failure `msg`) were not censored: real runs
  `remove_values` over the whole result, so `krikri` becomes `********` (and
  a value that IS the password becomes `VALUE_SPECIFIED_IN_NO_LOG_PARAMETER`).

## What this case pins

The task YAML is the failing kpg task shape adapted to localhost, with
`ignore_errors: true` so one transcript carries every shape. `expected.out`
is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case`.

`env.txt`:

- `PYTHONPATH`: both engines must import PyMySQL to get past the module
  bootstrap's driver gate; on this box PyMySQL lives in the pinned 2.21.6
  user site-packages, which the capture/replay scratch `HOME` hides.
- `ANSIBLE_DEPRECATION_WARNINGS=False`: real's ansible.mysql modules import
  `to_native` from the deprecated `ansible.module_utils._text` shim, and the
  short module name resolves through community.mysql's redirect table; krikri
  cannot print either deprecation. Neither is part of the shapes this case
  pins.

## Fix

- `data/argspecs.json` + `scripts/gen_argspecs.py` (EXTRA_OPTIONS): the
  `community.mysql.mysql_query` `session_vars` override is a dict, not a list
  of dicts (both FQCN keys now carry it).
- `plugins/mysql_query.cr`:
  - `check_type_list`/`check_type_dict` conversion for
    `positional_args`/`named_args`/`session_vars` (real's wordings), with
    Python truthiness for empty containers;
  - pymysql's interpolation (`%s`, `%(name)s`, `%%`, `escape_item`:
    `1.5e0`, backslash/quote escaping, `NULL`, argument-count and KeyError
    errors) moved to inside the statement loop, i.e. after the connect;
  - the TLS-material preflight before the connect_timeout check and the dial;
  - `remove_values`-style censoring of the whole result for `login_password`.
- `src/krikri/playbook_parser.cr`: `positional_args`/`named_args`/
  `session_vars` members keep their native YAML type on the JSON wire
  (member marker), because pymysql escapes an int as `1` and a string as
  `'1'`.
- `src/krikri/plugin_helpers/db_errors.cr`: `python_str_repr` picks Python's
  quote (`'No database selected'` vs `"Table 'x' doesn't exist"`), and the
  errnos real's wrapper prints are reconstructed for No database selected
  (1046), Duplicate entry (1062), Unknown system variable (1193), Unknown
  column (1054), Column cannot be null (1048), missing default (1364) and
  the foreign-key failure (1452).

The live-only half (query failures after a connect, session_vars actually
running, single_transaction, query_result value typing, interpolation text,
`USE`/comment-led statements) is in
`test/fixtures/divergence/live/cases.txt` and
`test/fixtures/divergence/2573-mysql-query-live-shapes/task.yml`; see
`test/fixtures/divergence/live/2573-mysql-query-NOTES.md`.

## Known gaps (not fixed here)

- A `YEAR` or `BIT` column makes the vendored crystal-mysql shard raise
  "not supported read": the shard has no decoder for those column types, so
  `SELECT * FROM t` over a table holding one fails where real returns
  `2020` / `b'\xa5'`. Fixing it needs a shard change (out of this repo).
- `execution_time_ms` is the statement's own wall-clock measurement, so two
  runs can never agree (like command/shell's `delta`). The kpg comparison
  has no mask for it - a harness-side gap, not a krikri one.
