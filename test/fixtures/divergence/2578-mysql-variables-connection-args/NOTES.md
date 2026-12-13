# #2578 - mysql_variables matches ansible.mysql 5.2.0's own value handling

- Issue: https://github.com/weirdbricks/krikri/issues/2578
- Class: coverage gap (one of the five mysql_* issues behind the same
  noisy kpg signature; see #2543 for the handshake half)

**What diverged.** `plugins/mysql_variables.cr` had the read/global-set
path roughly right but dropped or mis-modeled everything the module does
with a `value:` once a server answers, plus several connection-argument
shapes. Verified by running the same playbook through real
`ansible-playbook` 2.21.6 (ansible.mysql 5.2.0, PyMySQL 2.2.8) and
krikri, against a closed 127.0.0.1 port for the offline half and
`mysql:8.4` / `mariadb:11` containers for the live half:

- `config_file` (and every path-type param) was not passed through
  `os.path.expandvars`: `config_file: "$HOME/x.cnf"` was neither
  existence-checked nor reported expanded (`$HOME/x.cnf` instead of
  `/home/<user>/x.cnf`), so the wrapper branch and the text diverged.
- `login_unix_socket: ""` was treated as a socket path (the shard tried
  to open the empty filename, ENOENT); Python truthiness in
  `mysql_connect` makes it "no socket". `login_host: ""` was dialled as
  the empty host (getaddrinfo EAI_NONAME) where PyMySQL's
  `host or "localhost"` dials localhost.
- An empty `login_user`/`login_password` overrode the option file, where
  PyMySQL's `_config(key, arg)` falls back to the file and then to
  `DEFAULT_USER`.
- PyMySQL opens ca/cert/key while building its TLS context, before the
  socket dial, so absent material fails with the bare OSError text
  (`[Errno 2] No such file or directory`, `[Errno 21] Is a directory`);
  krikri dialled first and reported a refusal. A lone `client_key` is
  never opened (upstream passes it to `load_cert_chain` only with a
  cert).
- `typedvalue()` is Python's `int()`/`float()`: `"1_000"` is 1000,
  `"1e400"` is infinity and `"8.4.13"` stays a string. Crystal's
  `#to_i64?`/`#to_f64?` returned a string for the first, nil for the
  second and the string for the third, but krikri's comparison helper
  then parsed with `#to_f64` and CRASHED ("Plugin execution failed:
  Invalid Float64: ...") on any non-numeric server value when a value
  was given. Numeric-looking server values also compared through
  Float64, equating distinct big integers.
- `convert_bool_setting_value_wanted` is case-SENSITIVE (`'On'` is not
  `'on'`) and numeric (`1.0 in ('on', 1)` is true); krikri downcased
  (skipping a real change for `"oN"`) and missed `1.0` (crashing).
- `queries` is `query + "%s" % value` - Python's `str(value)` with NO
  quoting (`SET GLOBAL \`sql_mode\` = ANSI_QUOTES`) - while the executed
  statement is a driver parameter. krikri echoed the SQL it executed.
  The executed literal also needs PyMySQL's escaping: krikri doubled
  single quotes and left backslashes raw, so a value with `\\` stored
  one backslash where real stored two.
- `mode: persist`/`persist_only` never consulted
  `performance_schema.persisted_variables` (`check_mysqld_auto`): the
  wrong no-op verdicts and messages (`Variable is already set to
  requested value globallyand stored into mysqld-auto.cnf file.`,
  `Variable is already stored into mysqld-auto.cnf with requested
  value.`), the wrong `prev_value` for persist_only (real reports the
  persisted value, or `0` when nothing is persisted), and no
  `Server version must be 8.0 or greater.` failure on a server without
  the table (MariaDB) - where krikri went on to issue a SET PERSIST the
  server rejects.
- A non-finite value is rejected by PyMySQL's `escape_float` before the
  statement runs, so real fails with `inf can not be used with MySQL`
  (or `nan ...`), not a server error.
- A failed SET is `fail_json(msg=str(OperationalError), changed=False)`
  - PyMySQL's `(errno, "message")` tuple - where krikri printed its
  generic `MySQL error: ...` shape.

**Fix.**

- `src/krikri/plugin_helpers/mysql_variables.cr`: Python-faithful
  `typed_value` (int/float grammars, BigInt ints), Python `==` value
  comparison, case-sensitive/numeric `convert_bool`, PyMySQL
  parameter-escaping for the executed literal (backslash escaping,
  float `e0`), the unquoted `queries` echo, `python_str` and
  `non_finite_error`.
- `plugins/mysql_variables.cr`: the persist/persist_only flow
  (check_mysqld_auto, the two persist no-op messages, persist_only's
  prev_value/persisted comparison, `Server version must be 8.0 or
  greater.`), the SET-failure result, and the non-finite rejection.
- `src/krikri/plugin_helpers/mysql_connection.cr`: path-type
  `expandvars`+`expanduser`, Python truthiness for empty
  socket/host/user/password, and the TLS-file preflight
  (`tls_file_error`) run before the dial.
- `src/krikri/plugin_helpers/db_errors.cr`: errno reconstruction for
  the SET rejections real prints as tuples (1228, 1231, 1232, 1238).

**Fixture.** `2578-mysql-variables-connection-args` pins the offline
half: `$HOME`/`${HOME}`/undefined-variable `config_file` paths (with
`home/present.cnf` shipped so both the "unable to find" and the
"credentials" wrapper appear), empty `login_unix_socket`, empty
`login_host`, absent/directory ca_cert, an absent `ssl_cert` alias, and
a lone `client_key` that must still dial. Every connection targets
127.0.0.1:33399, where nothing listens, so no server is needed.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6. The capture tool's scratch `HOME` hides
`~/.ansible/collections` and the user-site PyMySQL, so the capture ran
with `ANSIBLE_SITE_PACKAGES` pointing at the 2.21.6 ansible package's
site-packages (where ansible.mysql 5.2.0 lives too); `env.txt` pins the
same `PYTHONPATH` for the replay's driver probe and silences the
`ansible.module_utils._text` deprecation real prints but krikri cannot
(2076's convention). `inventory.ini` pins
`ansible_python_interpreter=/usr/bin/python3`, so neither engine emits
the `discovered_interpreter_python` fact.

**Live-only half.** The value-handling and persist-mode shapes above
only exist once a server answers, so they are scheduled in
`test/fixtures/divergence/live/cases.txt` with the probe tasks in
`test/fixtures/divergence/2578-mysql-variables-live-shapes/task.yml`:
provision MySQL 8.4 (root/krikri on 127.0.0.1:33306) and MariaDB 11
(127.0.0.1:33307) as `scripts/db_tests.sh` does, reset them, run the
task file through both engines, and compare the transcripts. They were live-verified engine to engine on ansible-core
2.21.6 + ansible.mysql 5.2.0 against mysql:8.4 and mariadb:11 (47 probes
across three playbooks - read/set/idempotence, typedvalue/ON-OFF/equality
edges, persist and persist_only, the SET failure tuples, option-file
credentials and the MariaDB version check - all byte-identical), and the
pure value logic is pinned in-process by
`test/unit/mysql_variables_test.cr`.

The connection-argument fixes live in the shared
`MysqlConnection` helper, so every mysql_* plugin now expands path-type
params and applies Python truthiness to empty socket/host/user/password
the same way. `tls_file_error` is called from mysql_variables only;
mysql_db/query/user/info still dial before reporting absent TLS material
(out of scope here).

Known remaining edge (not modeled): a non-ASCII decimal-digit value
(`"٣"`) is an int to Python and stays a string here; a malformed
-but-readable CA/cert file fails inside PyMySQL's SSL parser where
krikri's preflight passes and the shard's own TLS error is reported;
and a `login_port: 0` (or empty `login_host`/`login_port` paired with an
option file naming them) follows PyMySQL's `port or 3306`/file fallbacks
only partially, since krikri never reads host/port out of my.cnf.
