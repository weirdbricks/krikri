# 2564 - mysql_info review: live-server findings

- Issue: https://github.com/weirdbricks/krikri/issues/2564
- Module: `ansible.mysql.mysql_info` (community.mysql redirects to it;
  ansible.mysql 5.2.0, ansible-core 2.21.6, PyMySQL 1.2.3)
- Servers used: throwaway `mysql:8.4` and `mariadb:11` (the images
  `scripts/db_tests.sh` starts, on 33406/33407 during the review), plus an
  unconnected `CHANGE REPLICATION SOURCE` row on the MySQL one so
  `SHOW REPLICA STATUS` answers.

The module returns a dozen nested structures built from the driver's own
typed values, so most divergences only exist once a server answers. They
were found by running the same playbook through real `ansible-playbook`
2.21.6 and `bin/krikri-playbook` against the same server and diffing the
`debug: var=r` transcript (sorted-key view) and, where key order matters,
`{{ r | to_json }}`.

## Fixed and live-verified (byte-identical after the fix)

- **NULL vs empty string.** `rows_as_hashes` converted every column with
  `read.to_s`, so a NULL became `""`. Real's DictCursor keeps None and
  `__convert`'s `int(None)` TypeError leaves it None: MySQL 8's
  `Password_reuse_history`, `Password_reuse_time`,
  `Password_require_current`, `User_attributes` and `password_lifetime`
  came out `""` where real prints `null`. Rows are now read with the
  column types preserved (see `rows`/`typed_cell`).
- **datetime rendering.** `mysql.user.password_last_changed` (TIMESTAMP)
  was `"2026-12-13 03:49:12 UTC"`; real hands the driver's datetime to
  Ansible's JSON encoder, which prints `datetime.isoformat()` -
  `"2026-12-13T03:49:12"`, with a `.ffffff` tail only when the
  microseconds are non-zero. A DATE column has no time part at all.
- **DECIMAL is a float.** MariaDB's `mysql.user.max_statement_time` is
  `DECIMAL(60,6)`; real's `__convert` sees a `decimal.Decimal` and calls
  `float(val)`, so the `users` entry is `0.0`, not the string `"0.0"`.
- **Python int() is unbounded and reads more spellings.** SHOW VARIABLES'
  `max_join_size`, `myisam_mmap_size` and `tmp_disk_table_size` are
  `18446744073709551615`, which real prints as a JSON number; krikri
  reported the digits as a string. The conversion now follows Python's
  `int()` (sign, whitespace, single underscores between digits) and
  emits anything past Int64 through the engine's bigint wire marker.
- **`SHOW ENGINES` passes raw values through.** Real's `__get_engines`
  never calls `__convert`, so a NULL is null and a numeric-looking
  comment stays a string; krikri mapped `""` to null instead.
- **users_info was missing four fields.** Real adds, per account:
  - `plugin` and `plugin_hash_string` from `get_existing_authentication`
    (MariaDB unions the legacy `password` column with
    `authentication_string`; MySQL reads `authentication_string`), and
    drops the `plugin_auth_string` twin;
  - `tls_requires` from `get_tls_requires` (`{"X509": None}` for
    `REQUIRE X509`, MariaDB's `ssl_type`/`ssl_cipher`/`x509_*` columns,
    MySQL's `SHOW CREATE USER` REQUIRE clause parsed with the same
    regex + `shlex.split` zipping real uses);
  - `locked` (`user_is_locked`'s `SHOW CREATE USER` + `ACCOUNT LOCK`
    search) whenever the row's `is_role` is `N` - MySQL's `mysql.user`
    has no `is_role`, so real reports it on MariaDB only;
  - MariaDB roles (a row with an empty Host) now take real's role form
    (`SHOW GRANTS FOR '<role>'`, no `@host`) instead of failing on
    `'<role>'@''`.
  Resource limits are read with their int type and a zero limit is
  dropped exactly like real. `*.*:USAGE` removal now removes only the
  first occurrence, and a grant of only `PROXY`/`GRANT` is skipped with
  real's exact set comparison.
- **`SHOW SLAVE STATUS` nesting.** Real keys the nested status on
  `Master_*` **or** `Source_*` (MySQL 8.0.22+ renamed the columns) and
  drops those six key columns from the per-user status itself. krikri
  only looked at `Master_Host`, so on MySQL 8.4 it returned `{}` where
  real returned the full nested entry. The nesting itself
  (`host -> port -> user -> status`) was already right.
- **`filter:` list handling.** A YAML list's elements are now carried as
  JSON (the same wire `mysql_db`'s `name:`/`mysql_query`'s `query:`
  use), because real strips each ELEMENT and matches it whole:
  `filter: ["version,databases"]` is ONE unknown name (it warns and
  collects everything) where the old comma-join made it two valid
  subsets. A list member that is not a string is converted with
  `check_type_str` first (so `[" version ", 1]` warns about `"1"`). An
  empty element is now kept - `filter: ""` is one unknown name and
  warns `filter element:  is not allowable, ignored` - and an empty
  string never silently means "no filter" (which is what `filter: []`
  is).

## Fixed in-process (no server needed), pinned by unit tests

- **TLS material is opened before the dial.** PyMySQL's
  `Connection.__init__` builds its SSL context - `create_default_context
  (cafile=...)` then `load_cert_chain(cert, keyfile=...)` - BEFORE its
  `0 < connect_timeout <= 31536000` check and before the socket dial.
  mysql_info dialled first, so an absent `ca_cert`/`client_cert`
  reported a connection refusal where real reports the bare OSError text
  (`[Errno 2] No such file or directory`, `[Errno 21] Is a directory`),
  and a missing ca_cert plus `connect_timeout: 0` reported the range
  message instead of the file error. `plugins/mysql_info.cr` now calls
  the `MysqlConnection.tls_file_error` preflight (#2578's helper) right
  after the connector identity and before the range check; a lone
  `client_key` is still not opened (upstream only passes it to
  `load_cert_chain` together with a cert).
  Pinned by `test/unit/mysql_info_tls_material_test.cr`.

## Why there is no in-process corpus case for this issue

Every mysql_info failure passes through the module's own connection
wrapper, which names the target interpreter's connector and version
(`unable to connect to database using pymysql <version>, ...`). A corpus
`expected.out` would pin this box's PyMySQL, and the corpus rules only
normalize values that differ between two runs of the SAME engine - CI
installs the distro `python3-pymysql`, a different version. That is the
same reason issue #2543 unit-tests mysql_info's wrapper instead of
recording it. The in-process fix is therefore pinned by
`test/unit/mysql_info_tls_material_test.cr` and
`test/unit/mysql_info_convert_test.cr`.

## Pinned in-process (live suite)

`test/integration/mysql_info_shape_gaps_test.cr` runs against the
33306/33307 containers (override with `KRIKRI_MYSQL_PORT` /
`KRIKRI_MARIADB_PORT`) and pins the NULL/datetime/DECIMAL/bigint shapes,
the users_info fields, the `filter:` list wire (through a real
`krikri-playbook` task, which is where the JSON wire is built) and the
scalar/empty filter spellings. It skips when neither server is up.

## Live-only rows scheduled in `cases.txt`

The same shapes are replayed engine to engine by
`2564-mysql-info-live-shapes/task.yml` (provision the containers, reset
them, run it through both engines, compare the dumps).

## Known remaining divergences (not fixed)

- **`\u007f` in JSON.** Crystal's JSON writer escapes DEL (0x7f) as
  `\u007f`; Python's `json.dumps` leaves it raw, and Ansible's encoder
  also escapes every non-ASCII byte as `\uXXXX`. A
  `caching_sha2_password` hash that happens to contain 0x7f (live:
  root's on MySQL 8.4) is the only observed hit, and it is a shared
  serializer divergence, not a mysql_info one.
- **module-option no_log masking.** AnsibleModule's `exit_json` runs
  `remove_values` over the whole result with `login_password`'s value,
  so real replaces every occurrence of that text in the result with
  `********` (a login_password that is a substring of another account's
  name or of a database name shows up masked in real's users_info). No
  mysql plugin scrubs its result this way; it is an executor-wide gap.
- **A readable but malformed CA/cert.** PyMySQL's SSL parser fails with
  OpenSSL text that embeds CPython's `_ssl.c` line number
  (`[X509: NO_CERTIFICATE_OR_CRL_FOUND] no certificate or crl found
  (_ssl.c:4346)`, `[SSL] PEM lib (_ssl.c:4093)`); the preflight only
  models the file-open errors, and reproducing the parser errors would
  pin one CPython build.
- **MariaDB's non-zero MAX_STATEMENT_TIME.** Real adds the Decimal
  resource limit to users_info and then crashes in Ansible's JSON
  encoder (`Value of unknown type: <class 'decimal.Decimal'>,
  0.500000`). krikri omits the key rather than reproduce a real crash.
- **TIME columns.** A `TIME` value would render as
  `timedelta.__str__`; no mysql_info collector reads one.
- **Proxy-only accounts.** Real appends a users_info entry with an
  empty `priv` for an account whose only grants are `PROXY`; krikri
  still skips such accounts (documented in the plugin header before
  this review).
