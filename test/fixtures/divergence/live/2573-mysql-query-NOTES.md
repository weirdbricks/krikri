# 2573 - mysql_query review: live-server findings

- Issue: https://github.com/weirdbricks/krikri/issues/2573
- Module: `ansible.mysql.mysql_query` (community.mysql redirects to it;
  ansible.mysql 5.2.0, ansible-core 2.21.6, PyMySQL 2.2.8)
- Servers used: throwaway `mysql:8.4` and `mariadb:11` (the containers
  `scripts/db_tests.sh` starts, on 33306/33307), root/krikri.

The in-process corpus case `2573-mysql-query-preflight` pins every defect
that exists before a server answers. The rows added to `cases.txt` cover the
shapes only a live server can show; the probe tasks are
`2573-mysql-query-live-shapes/task.yml`.

## Fixed and live-verified (byte-identical engine to engine, except
## `execution_time_ms`; pinned in-process by
## `test/integration/mysql_query_live_test.cr`)

- **query_result value typing** - real round-trips rows through
  `json.loads(json.dumps(rows, default=str))` over pymysql's DictCursor.
  krikri emitted the shard's raw values: DECIMAL as a float (`0.1` where
  real gives `"0.10"`), DATE/DATETIME with Crystal's ` UTC` suffix and no
  microseconds, TIME as `03:04:05` where Python's timedelta str is
  `"3:04:05"` (and `-1 day, 20:55:55` for a negative TIME), binary-charset
  columns as raw text (`"ABC"`) instead of `b'ABC'` / `b'\x00\xffA'`, and
  TINYINT/SMALLINT as strings. The plugin now informs each value from its
  `ColumnSpec` (type, `character_set == 63`, `decimal` scale, UNSIGNED flag)
  and renders Python's `str()/repr()` shapes.
- **query failures** - real fails with
  `Cannot execute SQL '<statement>' args [<python repr>]: (errno,
  "message")`; krikri printed `MySQL error: <message>` with no errno.
  `DbErrors.pymysql_error` gained the errnos statements raise (1046, 1054,
  1048, 1062, 1193, 1364, 1452) and now picks Python's repr quote, so
  `(1046, 'No database selected')` and `(1146, "Table 'x' doesn't exist")`
  both match.
- **argument interpolation** - `%s`/`%(name)s` now become pymysql
  `escape_item` literals: ints bare, floats `1.5e0`, NULL, `\\'`/`\\"`/`\\\\`
  escaping, `%%`, a list member as `(a,b)`; a too-many-args query fails with
  `not all arguments converted during string formatting` instead of silently
  dropping the extras. The values keep their native YAML types on the wire
  (PlaybookParser member marker), so `positional_args: [1]` binds `1`, not
  `'1'`.
- **session_vars** - real runs `SET SESSION <backticked var> = <value>` on
  the task's connection before the first statement; krikri ignored the
  option entirely (and the baked spec rejected it - see the in-process
  case). A rejected SET fails with
  ``Failed to execute SET SESSION `<var>` = <value>: (1193, "Unknown system
  variable '<var>'")``.
- **single_transaction** - real connects with autocommit off and commits
  after the loop, rolling the whole task back when a statement fails; krikri
  ran every statement autocommitted, so a failed second statement left the
  first one written. Both engines now agree on the rollback and the commit.
- **statement protocol** - real sends each statement through MySQL's text
  protocol (COM_QUERY); the shard's `DB#exec` prepares it, which the server
  refuses for commands it cannot prepare. `USE <db>` now works (real runs
  it), and a leading `/* comment */` before `SELECT` is classified as a read
  instead of being exec'd.
- **no_log censoring** - real's `exit_json`/`fail_json` run `remove_values`
  over the whole result with `login_password`'s value; krikri did not
  censor. A password value appearing in `executed_queries`, a
  `query_result` string or a failure msg is now masked (`********`, or
  `VALUE_SPECIFIED_IN_NO_LOG_PARAMETER` when the whole value is the
  secret).

## Still divergent (recorded here, not fixed)

- **YEAR and BIT columns** - the vendored crystal-mysql shard has no decoder
  for those column types (`MySql::Type::Year` has no `parse`/`read`,
  `Bit` neither), so any `SELECT` over such a column fails the task with
  `Plugin execution failed: not supported read` where real returns `2020`
  / `b'\xa5'`. A shard change, not a krikri-plugin one.
- **row-returning statements the read/write heuristic misses** - a
  statement that returns rows but does not start with a read keyword after
  its leading comments (`WITH ... SELECT`, `TABLE x`, a `CALL` returning a
  result set) is exec'd, and the shard then raises its own "Cast from
  MySql::ResultSet to DB::ExecResult failed" where real returns the rows.
  The classification is a prefix heuristic in both krikri plugins; making it
  exact would need a protocol-level "did this statement produce a result
  set" read, which the shard does not expose without executing.
- **BIGINT UNSIGNED above 2^63-1** - the shard decodes an unsigned BIGINT
  into a signed Int64 (bit pattern), so a value such as
  18446744073709551615 comes out negative where real returns the positive
  JSON integer. Same class as the YEAR/BIT gap: a shard type-map change.
- **`execution_time_ms`** - each statement's own measurement, different on
  every run of either engine (real's two runs disagree identically). No
  comparison mask exists for it in the kpg harness (command/shell's `delta`
  has one), so a successful mysql_query task can never compare
  byte-identically until that mask is added - harness-side, out of this
  repo.

## Reproduce

```bash
podman run -d --name krikri-2573-mysql -e MYSQL_ROOT_PASSWORD=krikri \
  -p 127.0.0.1:33306:3306 docker.io/library/mysql:8.4
podman run -d --name krikri-2573-mariadb -e MARIADB_ROOT_PASSWORD=krikri \
  -p 127.0.0.1:33307:3306 docker.io/library/mariadb:11
```

Then run `2573-mysql-query-live-shapes/task.yml` through
`ansible-playbook -i <local inventory>` and `bin/krikri-playbook` and
compare the transcripts (only `execution_time_ms` differs). The same shapes
are asserted by `test/integration/mysql_query_live_test.cr`, which
`scripts/db_tests.sh` runs and which skips servers that are not listening.
