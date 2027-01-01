# Known Missing / Known Limits

Deliberate limits only — decisions already made, with the reasoning attached. Nothing here is
waiting on anyone. Open gaps (defects with an unknown or unfinished fix) live in
[GitHub issues](https://github.com/weirdbricks/krikri/issues); round narrative lives in `git log`.

Parity bar: 100% behavioral compatibility with `ansible-playbook` for **core (`ansible.builtin`)
modules** and for community modules explicitly promoted to supported. A divergence rooted in an
**unsupported** community module is out of scope (see `krikri-role-tester`'s
`COMMUNITY_MODULE_MISSING` and `SUPPORTED_COMMUNITY_MODULES`).

## Test-suite environment notes

- Docker plugin tests talk to the user's podman API socket; if `podman.socket` is "listening" but
  `/run/user/$UID/podman/podman.sock` is missing, run `systemctl --user restart podman.socket`.
- One `statvfs` test can flake under parallel workers (passes alone).
- Live PostgreSQL/MySQL tests skip silently without a server. Use `scripts/db_tests.sh` (starts
  postgres on :15432 and mysql:8.4 on :33306, then tears them down) when touching DB drivers.
- The PostgreSQL CLI smoke test needs a server no newer than the host's `pg_dump` major (real
  ansible fails identically, #2659).
- `docker_image_build`'s nonexistent-`path` test skips where `docker` is podman's shim.
- The `1961-mysql-connect-timeout` corpus case needs `192.0.2.1:3306` to BLACKHOLE; a host that
  REJECTS it fails on errno wording.
- **Running out of disk space diverges by runtime footprint, not behavior** (ansible's python-apt
  payload vs krikri's plugin upload), so it is environment, not a gap (#1369, #1355). The microvm
  backend now grows guest disks to 10G.

## Deliberate limits (decided, not defects)

Do not re-litigate without new evidence — open an issue if new evidence turns up.

### `ansible_shell_type` is validated; `ansible_shell_executable` is honored on SSH; `ansible_remote_tmp` is a no-op

There is no shell-plugin layer: modules are compiled binaries exec'd directly, so no remote Python
and no per-task `ansible-tmp-*` directory exists.

- **`ansible_shell_type` is validated, not ignored (#2879).** Real checks the value against
  shell-plugin filenames (case-sensitive, no alias table), so anything except unset/`sh` fails with
  `Could not find the shell plugin required (<value>).` at the same point real does it (after
  `when:`, before the action, including gathering and handlers). Windows names (`cmd`, `powershell`)
  fail with krikri's Windows-unsupported message (#1695). `failed_when: false` cannot rescue it;
  `ignore_errors: true` can.
- **`ansible_shell_executable` is honored on SSH (#3048).** Remote commands, `<shell> -s` scripts
  and the persistent daemon launch are wrapped `<executable> -c <quoted>`, default `/bin/sh`. The
  local connection still execs plugins directly, so the variable is accepted without retargeting;
  `shell:` keeps its own `executable:`, `command:` never runs a shell.
- **`ansible_remote_tmp` is accepted and ignored everywhere (#2879).** Krikri creates no per-task
  remote temp dir (binaries are pre-uploaded), so there is nothing to relocate and no bad path to
  fail on.

### AWS SSM connections: deliberate v1 limits

`ansible_connection=aws_ssm` (and `amazon.aws.`/`community.aws.` spellings) is a native transport:
no AWS CLI, no `session-manager-plugin`, no S3 bucket.

- **No S3, by design.** Bucket/plugin/addressing options are accepted and ignored with a one-time
  warning; files and plugins travel over the session.
- **`ansible_user` is not a login user.** The session runs as the document's run-as user
  (`ssm-user`); `become`/`become_user` is the way to switch privileges.
- **Linux shells only; Windows will not be added (#1695).** A PowerShell shell type or Windows
  os_family/system fails before a session opens. `winrm`/`psrp` are refused as unsupported
  connection plugins (not mapped onto ssh — #2881); there is no winrm/psrp transport.
- **No port forwarding, no SSH-over-SSM, no smux** — non-goals.
- **`async:` works**, session is the job's lifetime: a detached `nohup`/`setsid` worker writes
  `~/.ansible_async/<jid>`; the agent does not reap detached children when the session ends (#1693).
  No controller-side kill on `async:` timeout (same as ssh).
- **`synchronize:` works, push and pull.** Controller rsync runs unchanged; a small uploaded
  `krikri-ssm-pipe` bridge gives the target's `rsync --server` real pipes over the pty (length-
  framed, with a workaround for a 3-byte high-byte output tail the agent drops). Limits: target
  needs `bash` and writable exec-capable `/var/tmp`; ssh-only options have no effect; bridge is
  controller-arch only (foreign arch fails as exec-format error); a `delegate_to:` shape that would
  make rsync dial ssh fails cleanly.
- **Credentials:** env statics, web identity, shared profiles (`role_arn` + `source_profile`/
  `credential_source`, `mfa_serial`, `credential_process`, SSO cache), ECS container credentials and
  IMDSv2. Interactive MFA-token AssumeRole prompts on the terminal.
- **Session lifetime:** Amazon's idle timeout and 1-hour cap still apply; a session dying
  mid-command fails the task rather than re-running.

### AWS SSM four-way comparison: console parity baseline (issue #1691)

The #1664 four-way comparison (ansible/krikri × ssh/ssm) found a one-`ok` recap delta that was
**not** a krikri counting defect: it came from a warm `ANSIBLE_GATHERING=smart` +
`community.general.pickle` fact cache skipping `Gathering Facts` on one host. With the fact cache
cleared/disabled (or `ANSIBLE_CACHE_PLUGIN=memory`, `ANSIBLE_GATHERING=implicit`) and no TTY, the
two consoles match byte for byte (`ok=12 changed=6`). So: normalize four-way runs (clear the cache,
`ANSIBLE_NOCOLOR=1`). Remaining transport-only tier-3 differences are Ansible's S3/session-manager
notices and an interpreter-discovery warning.

### A non-string `import_tasks:` file value crashes real Ansible; imitated only for play-level tasks and handlers

`import_tasks: {file: 46}` makes real `ansible-playbook` die at load with an uncaught Python
`TypeError` and rc=250 (`[ERROR]: Unexpected Exception ... '_AnsibleTaggedInt' has no len()` +
tracebacks). Krikri counterfeits that crash byte for byte (rc=250 included) for a play's tasks,
pre-tasks, post-tasks and handlers (`StaticImportNonStringFileError`, #1122). Imports in contexts
whose frames that render does not cover (a role's tasks, block-nested, nested in another imported
file) still diverge the old way (missing-file error, rc=1). Issues #934, #945, #1122.

### Nested/non-string tag crash surfaces are not imitated (issue #3625)

2.21.6 crashes at load (rc=250, uncaught `TypeError`) on nested tag lists/dicts and non-string tags
in `--list-tasks`/`--list-tags`. Krikri does not reproduce those Python crash surfaces (it flattens
and stringifies instead). The real behavioral gaps — comma splitting, native-typed tag selection,
post-validation refusal of float/date tags — are matched byte for byte (`3625-*` cases). Real's
error chain prints the tag list in Python `set` order (hash-randomized for mixed types); krikri
prints loaded order, so a multi-tag repr only matches when the order is unambiguous.

### Fact gathering does not need Python on the target

Real `Gathering Facts` fails without `/usr/bin/env python3`; krikri's `setup` is a compiled binary
and proceeds. Inherent to the compiled-module design.

### A task that deletes Ansible's own in-flight module payload fails only real Ansible; krikri runs it fine (issue #1795)

Real stages module payloads under `<remote_tmp>/ansible_ansible.legacy.<module>_payload_<rand>/`
and reads them lazily, so `rm -rf /tmp/* /var/tmp/*` kills the running module. Krikri's binaries are
self-contained, so the cleanup just succeeds. Matching this would mean staging decoy payloads to
sabotage; not done. Accepted divergence (round 29926405, `logs___1795578916`).

### The static-musl Linux release binary cannot reach a musl host's `crypt()`

`password_hash` dlopens libxcrypt/libc's `crypt`/`crypt_gensalt` like Ansible's `CryptFacade`, so
glibc hosts match byte for byte and a bare musl `crypt()` matches too. But the shipped static-musl
release binary's static `dlopen` is a stub, so on an Alpine/musl host it reports the libxcrypt-
missing error where a Python Ansible would succeed. Deliberate: statically vendoring libxcrypt into
the release build is not worth it for one filter on a distro the static binary avoids depending on.

### No automatic cross-compilation of plugin binaries for a foreign-arch target

An x86_64 controller managing an aarch64 target needs aarch64 binaries (real ships Python and has
no such constraint). Krikri probes `uname -m` per target and: same arch → default `plugins/`;
different arch and `plugins-<arch>/` exists beside the binary (or `bin/plugins-<arch>/`) → those
are uploaded; different arch and no build → fails immediately with `PluginArchUnsupportedError`
(host is NOT UNREACHABLE; first task fails and the host halts). Deliberate: no cross-compile; run
`./build.sh` on a machine of the target arch and copy `bin/plugins/` to `<install>/plugins-<arch>/`.
Verified live 2026-10-11 with an aarch64 `uname` shim.

### External module plugins (issue #1755): v1 limits

`--plugin-path DIR` (repeatable) and `KRIKRI_PLUGIN_PATH` load target-side `module` plugins built
outside this tree (any executable, krikri's JSON protocol). Layout and rules in
`docs/external-plugins.md`. Limits:

- **`module` plugins only.** No action/filter/test/lookup/callback/Python/collection/inventory/
  connection/strategy/vars/become plugins, manifests or shared-library loading.
- **Per-platform binaries required**, no cross-build, no flat fallback: a differing platform key
  resolves `plugins-<key>/<name>` only (early `PluginArchUnsupportedError`). Static linking
  recommended.
- **Daemon-ineligible:** never served by the persistent ssh/local daemon; takes the one-shot or
  script transport (same results, forfeits daemon speedup).
- **Flat names** `[A-Za-z0-9][A-Za-z0-9_.-]*`: no namespace stripping, no shadowing a built-in or
  known alias, no `plugins-` prefix, no duplicate across roots. Can shadow a removed-module
  tombstone like a role's `library/<name>`.
- **Trust boundary:** roots must be real, listable, not symlinks, not group/world-writable, owned
  by user or root; plugin files regular executables; `## <key>` dirs real directories.
  `KRIKRI_PLUGIN_PATH` is the only injection route (inherited by child processes).
- **`--plugin-path` is krikri-only**; `library/`, `ANSIBLE_LIBRARY`, `ANSIBLE_*_PLUGINS` keep
  Ansible's meanings; `krikri-lint` has no `--plugin-path` in v1.

### Docker TCP-unreachable wording embeds a Python heap pointer

Real prints `HTTPConnection object at 0x7f...>` with a live per-process Python heap address; krikri
prints its own hex address in the same wording. Both vary run to run, so that field is unmatchable
by design; krikri's fixed-width 12-hex address is pinned by
`test/unit/docker_connect_error_test.cr`. Same for the unresolvable-`docker_host` branch
(`NameResolutionError`, #2138). Every other docker failure surface is verified (#6).

### mysql shard's `VerifyCA` mode also verifies the hostname

Crystal's `OpenSSL::SSL::Socket::Client(hostname:)` always installs a host check when verification
is on, so `ca_cert` + `check_hostname: false` is stricter than PyMySQL's chain-only `VerifyCA`.
Needs a driver fork release; decided 2026-11-11.

### mysql `connect_timeout` bounds only the TCP connect, never the handshake read (issue #1961)

Deliberately PyMySQL's shape (verified against 2.21.6 + ansible.mysql 5.2.0 + PyMySQL 2.2.8):
`connect_timeout` applies to `socket.create_connection` only, then the socket timeout resets to
`read_timeout` (None), so a silent peer hangs both engines. Also: the AF_UNIX connect is unbounded
(needs an exhausted backlog to hit); the MySQLdb/libmariadb connector's timeout wording is
unverified (only the PyMySQL path is live-verified and pinned by `1961-mysql-connect-timeout`).
Out-of-range `connect_timeout` fails with PyMySQL's own `connect_timeout should be >0 and <=31536000`
message; a non-integer on `mysql_db`/`mysql_user` is dropped by the URI builder and runs unbounded
(tracked as #1975 alongside #1976).

### `password_mechanism=sshpass` is not implemented (askpass is always the fallback)

krikri uses `sshpass -e` when installed, else OpenSSH's `SSH_ASKPASS`. A play setting
`ansible_ssh_password_mechanism: sshpass` without `sshpass` installed succeeds here where real
fails. Decided 2026-10-08: lenient.

### Callback-plugin emulation covers exactly two shapes; everything else is skipped with a warning

No generic callback architecture. `ANSIBLE_CALLBACKS_ENABLED` implements exactly the
`ansible.posix.profile_tasks` spellings (only when the plugin source really resolves), and
`ANSIBLE_STDOUT_CALLBACK` implements only `oneline` + no-op `default` (other values are a hard
startup error). Every other callback is warn-and-skipped like upstream (`Skipping callback plugin
'X', unable to load` for unresolvable; krikri's own message for loadable Python callbacks). Custom
callbacks are never executed; listing modes print no callback warning. Consequences:

- `profile_tasks` is matched by name without checking its source resolves (issue #2829); on a
  controller without ansible.posix real prints a skip warning and no timings, krikri prints timings.
- `profile_tasks`' config knobs (`PROFILE_TASKS_TASK_OUTPUT_LIMIT/SORT_ORDER/SUMMARY_ONLY`) and the
  `-vv+` `task path:` lines are not implemented.
- Other aggregate/stdout callbacks (`minimal`, `dense`, `json`, `-t/--tree`) error; `-v` output is
  unchanged; a task-level error's `[ERROR]` chain collapses to oneline's line; looped
  `include_tasks`/`include_role` print one line per iteration instead of one aggregate.
- `ANSIBLE_CALLBACK_WHITELIST` (removed upstream ≥2.12) is not read.

### Third-party strategy plugins are refused at startup

`strategy:` resolves `linear`/`free`/`host_pinned`/`debug`. Any other name found on Ansible's
strategy loader paths stops at startup with `[ERROR]: Strategy plugin '<name>' (<path>) cannot be
executed by krikri-playbook; ...` (rc 1) — running it as linear let plays finish with results the
plugin never produced (#1439/#1456/#1657). Unknown names fail with Ansible's own `Invalid play
strategy specified: <name>`; `debug`'s interactive prompt is not implemented.

`KRIKRI_STRATEGY_RETRIES=<n>` (+ `KRIKRI_STRATEGY_RETRY_DELAY`, default 5) is the explicit opt-in to
a degraded linear run with Ansible's retry semantics and deprecation pair (#1542, corpus case
`1657-strategy-plugin-retry-fallback`). Decided 2026-11-20.

### Vars plugins: legacy `.py` plugins run, collection plugins do not

A legacy `VarsModule` under the loader paths (including the `use_vars_plugins: true` constructed
pass, #1474/#2822) runs via a controller-side python3 with ansible available. A collection vars
plugin is **not** executed (no collection-loader seam for imports; all passes affected), so its
vars stay undefined. Confirmed against 2.21.6 (`2822-constructed-custom-vars-plugins`).
Decided 2026-12-14.

### `ansible.cfg` is read for sixteen keys; every other setting is env-var or play-var only

Locates `ansible.cfg` like Ansible, but reads only these keys (env form outranks the file, relative
ini paths resolve per Ansible's `ConfigManager`): `[defaults] inventory`, `roles_path`, `library`,
`collections_path`, `callback_plugins`, `callbacks_enabled`, `stdout_callback`, `remote_user`,
`deprecation_warnings`, `forks`, `host_key_checking`, `poll_interval`, `show_custom_stats`;
`[ssh_connection] ssh_args`, `host_key_checking`; `[inventory] enable_plugins`.

- `deprecation_warnings` is the only output-suppression key (its hint names it, #1660).
- `show_custom_stats` is the only output-enabling key (`CUSTOM STATS:` block, #2604).
- Every other ini key is ignored (e.g. `inject_invocation`, `fact_caching*`, `[defaults]
  gathering`, `profile_tasks` knobs); the env/play-var forms still work.
- No general INI parser is planned; the sixteen cover keys that changed outcomes (#1478, #1660,
  #2010, #1682, #2196, #2604). Decided 2026-11-07, amended through 2026-12-23.

### One playbook file per invocation

Exactly one playbook file per invocation; a second positional file is an error. `ansible-playbook`
accepts several. Run them one at a time or merge the plays.

### Output-parity tiers: the cosmetic warning tier is best-effort, not a divergence to fix

- **Tier 1 — behavior:** exit code, per-task results, RECAP counters, host state. Every difference
  is a defect.
- **Tier 2 — structured output:** result fields, JSON shape/key order, `no_log`, fatal wording,
  `Origin:` context. A difference gets an issue.
- **Tier 3 — cosmetic warnings:** `[WARNING]`/`[DEPRECATION WARNING]` text/order/dedup, emulated
  Python-internal notices. Fixed opportunistically, never a blocking divergence issue.

The corpus tests stay exact in all tiers for what krikri already matches. Decided 2026-11-18.

### Console-output differences from ansible-core 2.21.6 that cannot be matched

Target is byte-for-byte stdout/stderr/rc, except:

- Per-run randomness: temp names, string-set order when `PYTHONHASHSEED` is not pinned (krikri
  reproduces CPython's order under seed 0 via `src/krikri/py_set.cr`; integer sets always match),
  and the order of multiple invalid options in one error. Covers `difference`/`symmetric_difference`
  loops (#355), `filesystem`'s `FSTYPE-SET-ORDER`, `firewalld_info` zone notes (#2621, #1628),
  `unarchive` handler reasons (#255/#112), `openssl_csr`/`postgresql_privs` set orders.
- `uri:` result's `date` header (server wall clock, unmatchable; masked in `output_parity.sh` and
  `Compare`, not yet in the generator — kpg #1073).
- `validate:` stderr with haproxy's PID `(590)` (masked in `output_parity.sh`; role-tester needs its
  own mask — #1090).
- `-vvv` mechanics lines (no interpreter/module file/staged tmp dir exists), and `copy:`/`template:`
  `-vvv` `invocation.module_args` naming a random staged file (masked).
- Malformed `-e '{...'` (Ansible exits 4 with a longer chain); `--version`, `--help` and unknown
  options (Ansible's own option set); multi-host task-line ordering (hash/fork order); quote-soup
  task args (backslash handling); broken `with_*` loop source; `template:` `output_encoding:` as a
  YAML list; wrong-typed `defaults_from`/`tasks_from` set order; non-string list/dict on flattened
  params (`debconf` value, `copy` `remote_src`); `apt` update-cache retry wording/jitter (#220).

### Differential-fuzz residual leniency between the two Jinja evaluators

What remains after triaging `bin/differential_fuzz` is deliberate: two-raw-string and
numeric-string-vs-number orderings, per-filter argument type leniency, `not (...)` around an
unimplemented construct, bare-callable attributes, and lenient chains off a lenient undefined.
Predicates live in `src/krikri/differential_fuzz/runner.cr` (`KNOWN_DIFFERENCES`), pinned by
`test/unit/differential_fuzz_test.cr`; the sweep binary builds only with `--differential-fuzz`.

### Unsafe-data taint is a provenance-closed registry, not an AnsibleUnsafe type

Instead of a marker type, krikri registers hostile texts in a global registry closed under
derivation, so every later re-render refuses them by text. Same verdict for every shape tested,
but structurally approximate: a new re-render path must extend
`test/integration/unsafe_data_test.cr`.

### `fetch:` refuses a destination that escapes `dest`, stricter than Ansible

A `src` whose `..` components escape `dest` fails with "Detected directory traversal ..." instead
of writing. Real 2.21.6 writes through (its CVE-2019-3828 guard doesn't fire; re-verified
2026-11-07). Deliberate safety choice; non-escaping paths match byte for byte.

### Modules do not log "Invoked with" lines to the target's syslog/journal

Real modules write `ansible-<module> Invoked with ...` to syslog/journal; krikri's do not. A role
archiving `/var/log` therefore sees `changed` on a warm real run vs `ok` on krikri
(`deekayen.log_mailer`). Deliberate: ~148 plugins writing host-specific log entries for no
playbook-relevant behavior.

### `ansible_version` is pinned to a fixed ansible-core release, not this project's own version

Reports `2.21.6` regardless of the installed ansible-playbook. Version-gated role features need a
2.x-shaped target; it will not drift.

### krikri's name resolution never consults an installed ansible-core or collections tree

No runtime dependency on an Ansible installation: builtin name/redirect tables, captured collection
plugin trees, pinned collection releases, action-plugin inventory and `module_utils` deprecation
data all come from baked tables (`builtin_module_names_data.cr`, `collection_runtime_data.cr`,
regenerated by `scripts/gen_*_runtime_data.py`, checked in CI). The only scan of installed
`ansible_collections` is for Python plugin execution (imports of an executed module/plugin), which
is deliberately environment-based. Consequences:

- A playbook-adjacent `collections/` tree or `COLLECTIONS_PATHS` is the supported name source;
  collections installed only in site-packages are not (see the next subsection, #2831).
- Load-time refusal happens only where the baked tables prove a miss (BARE redirect to a missing
  collection module, unknown FQCN namespace, missing pinned release, unresolvable `ansible.builtin`
  leaf, unresolvable bare name) — issues #2895, #1986, #2476, #1909, #2246, #2497, #3131. Escapes
  real's loader has stay (`library/`, external plugins, playbook-adjacent collections, lazy
  `action:`/`local_action:`). Anything else falls back to the unavailable-module flow (skip a
  `when:`-gated task; reachable ones report `uses unimplemented plugin` and exit 4; check-mode-only
  unported modules stay silent, #1647/#1744, e.g. google.cloud `gcp_*` mutators).
- Version gates, `collection_version` wire and `module_defaults: group/<name>` come from the pinned
  snapshot (ansible.posix 2.2.2, community.docker 5.2.1, amazon.aws 11.5.1, containers.podman
  1.17.0, ...), overridden only by a playbook-adjacent `collections/ansible_collections` tree's
  MANIFEST.json.
- Counterfeited Python traceback frames use the captured install path (`AnsibleInstall::CAPTURED_PACKAGE`).

#### Collections on the controller's python `sys.path` are not searched (issue #2831)

Real also searches every `sys.path` entry carrying `ansible_collections/` (how `pip install ansible`
bundles collections). Krikri does not: a collection must be playbook-adjacent
(`collections/ansible_collections/...`) or under `COLLECTIONS_PATHS`. Reasons: (1) it makes
resolution depend on whichever bundle the controller has; (2) only the playbook-adjacent tree's
module sources are executed (mixing an installed module with baked argspecs/version gates would
mix releases); (3) it would make the suite a property of the developer machine (15 specs fail with
installed trees searched). Accepted: pip-bundle-only playbooks get role-not-found /
couldn't-resolve-module; the playbook-side fix is `ANSIBLE_COLLECTIONS_PATH=<dir>` or linking the
tree beside the playbook. Decided 2026-12-14.

### Module argument specs are a captured collection snapshot, not the target's installed collection

`data/argspecs.json` is captured from CI-pinned collections and replayed on every run. A host whose
distro ships an older collection validates differently under real (#1319: Ubuntu microVM's
community.docker 3.7.0 vs the captured 5.2.1; the fix belongs in the harness, pinning collection
versions). `krikri-lint` has the same limit; `testing/lint/parity.py` puts the capture trees first
on ansible-lint's search path so verdicts are about the captured releases (#2188).

### The benchmark's two microVM goldens install different Python interpreters, so a module's missing-library gate can diverge

The rocky reference golden adds `python3.12` (for ansible-core 2.21.6) while the krikri golden has
only `python3.9`; discovery picks different first-hit interpreters, so a missing-library gate can
fire on one side only (#1348 `requests`, #1394 `PyMySQL`). Given ONE host both engines print
byte-identical output (pinned in `test/unit/mysql_connection_test.cr`). Harness fix: install
`requests` and `PyMySQL` for the reference python3.12.

### `aem_design.aem_license`'s `no_log`-vs-fail-hard divergence is a human security judgment call

A borderline security-sensitive `no_log` masking edge case, deliberately left for a human to decide.

### Role-private custom `action_plugin`s run through the controller's own python3, with a bounded API

A role's/playbook's `action_plugins/<name>.py` (or a playbook-adjacent collection's
`plugins/action/<name>.py`, #2821) runs on the controller via `src/krikri/python_action_runner.cr`
with the real `ActionBase`, stub task/connection/play_context and a real `Templar`;
`self._execute_module(...)` dispatches through krikri's own module runner (#399, #519, #411, #669).
Limits: needs a controller python3 that can import `ansible`; stubs cover only the API surface
plugins in scope use; without python3/ansible it fails with the historical `role-local Python action
plugin (...) is not supported by krikri` message.

### Python connection plugins are resolved but not executed (their tasks fail)

A custom/resolvable connection plugin (`ANSIBLE_CONNECTION_PLUGINS`,
`connection_plugins/`, a collection's `plugins/connection/`, `ansible.legacy.<name>`, and
`containers.podman.podman`, `winrm`/`psrp`) is found on Ansible's loader paths but its code never
runs: every task/gathering/handler using it fails with `Task failed: the connection plugin 'X'
cannot be executed by krikri-playbook (Python connection plugins are not supported)`. Running it
would mean reimplementing Ansible's whole connection lifecycle; substituting a transport hid real
failures (#1457, #1541, #1658, #2881).

### Unimplemented community.general filter long tail (usage-audited, watchlist not backlog)

Unimplemented: dict-key filters (`keep_keys`, `remove_keys`, `replace_keys`, `dict_kv`,
`groupby_as_dict`), `lists_*` family, `accumulate`, `counter`, `crc32`, `random_mac`,
`unicode_normalize`, `from_csv`, `from_ini`/`to_ini`, `from_toml`/`to_toml`, `json_diff`,
`json_patch`, `hashids`, `reveal_ansible_type`, `to_<time-unit>`, `to_prettytable`. A Sourcegraph
audit showed near-zero real usage; each is implemented on first live hit (`version_sort` was the
first, #3012). All `ansible.builtin` and Jinja-native filters are covered (`KNOWN_FILTER_NAMES`,
including bit-exact `random`, `groupby`, `win_basename`/`win_dirname`).

### Init systems and package managers

- **Upstart not implemented** (detection covers systemd/OpenRC/SysV in Ansible's precedence; upstart
  fails clearly).
- **`service_facts:`** covers systemd and SysV; upstart/chkconfig/OpenRC scans are absent (empty
  result reported skipped, not an empty dict).
- **`package:`** full backends for apt/dnf/yum; zypper has only the shared pre-probe surface
  (#3214) and fails once it would run; pacman/apk/pkgng fail by name. Targets are Ubuntu and
  RHEL-family hosts; apk would also need a musl plugin build.

### Narrowly-scoped module ports removed (issue #1753)

Six removed in 2026-11: `community.rabbitmq.rabbitmq_user`, `community.general.java_cert`,
`community.general.maven_artifact`, `community.general.pacman`, `community.general.pkgng`,
`community.general.elasticsearch_plugin` — each only closed one divergence on unsupported host
families and cost ~3.4k plugin LOC. They take the normal unavailable-module path. Six others came
back after live roles: `snap` (#1775), `zypper` (#1850, probe-only), `rabbitmq_plugin` (#2228/#2631,
full), `zfs` (#2531), `zypper_repository` (#2636), `deploy_helper` (#2003).

### `community.libvirt.virt_net`'s facts/info omit `dhcp_leases` (issue #2635)

Krikri drives `virsh`, whose only lease view (`virsh net-dhcp-leases`) lacks epoch expiry,
`prefix` and `type`; a reconstruction can't be verified without a live libvirtd+DHCP lease, so the
key is deliberately absent. Every other fact key matches.

### Arbitrary Python

- **Custom `lookup_plugins/*.py` run on the controller** (`PythonLookupRunner`, both evaluators),
  on the controller python3 with a built-in `ansible` stand-in when the package is absent. Known
  limits: `self._templar` is `None`; under the stand-in only `set_options`/`get_option` values the
  plugin set itself resolve; degrades to undefined with no python3 or unsupported imports.
- **Custom `vars_plugins/` run once at inventory-parse time** (`PythonVarsRunner`); role-adjacent
  `vars_plugins/` are not scanned, and a raising `get_vars()` is warned about instead of aborting
  (so `gekmihesg.openwrt`'s controller-patching plugin is skipped and the play runs, #1844/#1908).
- **Arbitrary modules** run on the target via the `py_module` plugin, with sources from role
  `library/`, loaded roles, playbook-adjacent `library/`, `[defaults] library`/`ANSIBLE_LIBRARY`
  and the playbook-adjacent collection tree. A source-less reference warns at parse time and exits
  4 when reachable (Ansible refuses at parse time and runs nothing — the run-differs half stays).
- **Installed collections and collection filters are not executed**: a module reference reports
  "unavailable modules" (not-found direction of #2831); a filter fails with `No filter named 'x'.`
  (`PythonFilterRunner` is role/playbook `filter_plugins/` only). The `bodsch.*` roles keep
  diverging by design.

### Fact caching

- **Backends:** `jsonfile` and `community.general.pickle` (bidirectional with ansible-core, #1838);
  `redis`/`memcached` unsupported; `memory` is the in-run store.
- **Pickle reader is an allowlist, not an unpickler:** value opcodes plus ansible's datatag/unsafe
  markers as inert strings; anything else is refused whole, so a hostile cache file can at worst
  be a cache miss.
- **An unparseable entry is never overwritten** (no narrower fact set written over another
  engine's entry); a truncated/non-mapping/`jsonfile`-backend file is replaced so a bad entry heals.
- **Settings come from `ANSIBLE_*` env vars only** (`ANSIBLE_CACHE_PLUGIN`,
  `_CONNECTION`, `_TIMEOUT`, `_PREFIX`); `[defaults] fact_caching*` ini keys are not read.
- **A corrupt cache file is only a miss here; ansible aborts (rc 1).** Deliberate: a cache must
  never fail a play.
- **Every applied fact layer is persisted**, a cacheable `set_fact` with real's tagged encoding.
  Gathered-fact KEY ORDER still follows krikri's order, not setup.py's insertion order (deferred,
  #2840/#2841); real's `Deprecated` tag is not modeled.
- **Cache files are atomic and 0600** (ansible's are 0644); file naming matches `_sanitize_key`.
- A shared cache can differ by one `ok` when one side starts warm; normalize comparison runs with
  `ANSIBLE_GATHERING=implicit` or a cleared cache.

### Templating

A `Markup` piped through a JSON-level string filter comes back a plain `str` (real keeps the
markupsafe subclass); `type_debug`, `string`, `splitext`, `tojson` and variable reads do keep the
type (#2890).

### `replace:` pattern syntax is checked by a targeted Python-re scanner, not a full re._parser port

`replace` compiles patterns with Python's `re`, where a rejected pattern kills the module. Since
PCRE2 accepts a superset, krikri runs a Python-re scanner (`PythonPattern` in `plugins/replace.cr`)
and translates PCRE2 compile errors to Python's wording/position. Covered: PCRE-only extensions/
escapes, inline-flag rules, `\uXXXX`/`\Uhhhhhhhh` rewriting to `\x{...}`, Python's `\Z`, group
names/backrefs/octal escapes, class ranges, look-behind rules incl. backrefs to groups defined
inside a look-behind. Remaining PCRE2 representational limits: quantifier bounds >65535 on grouped/
alternation atoms, and fixed-width look-behinds wider than 65535, fail where Python compiles.
`\N{...}` names come from a baked table (`unicode_names_data.cr`, regenerated with
`gen_unicode_names_data.py --check`); undecodable bytes map to U+F780+b instead of Python's
surrogate range because PCRE2 rejects raw surrogates.

### Cosmetic differences (both engines fail; only the wording differs)

- An erroring task NAME renders an inline `<< error ... >>` banner instead of Ansible's
  `[WARNING]: Encountered 1 template error`; no outcome/recap change.

### Test-environment notes: output that is nondeterministic by nature

- **`samba-tool` stderr** carries log timestamps, pids, ASLR stack addresses and a random repack
  record (`uspdev.sambadc`; masked in role-tester).
- **Host-key fingerprints and `stat` timestamps** are per-host (`HomeSecExplorer.sshaudit`).
- **Mounting tmpfs over `/tmp` kills real's own module run** (`hannseman.raspbian`): ansible unpacks
  payloads into `/tmp`, krikri's binaries are standalone — an execution-model artifact.
- **`mount_facts` repeat-mounts warning order** follows `/proc/self/mounts`, which podman randomizes
  per container (#1236).
- **Failed `npm install` names a per-run debug log** (`_logs/<timestamp>-debug-0.log`); every other
  field matches (#1374, #1970).
- **`file:` `state: touch` `--diff` timestamps** are wall-clock (`atime`/`mtime` pairs); key order,
  transition and hunks match (#1503/#1759/#1807).
- **`assemble:` `--diff` header names a per-run staging file**; `backup:` leaves
  `<dest>.<pid>.<timestamp>~` (#1539).
- **`copy:` `--diff` with falsy content** names a per-run staging dotfile (`#2050/#2073`).
- **`known_hosts:`** check-mode diff and `hash_host: true` are salted with `os.urandom(20)` every
  run; krikri implements the same algorithm (`KnownHostsKey.hash_host_line`) (#2053, #1784/#1785/#1787).
- **`hostname:` `--diff` before side** is the run host's own name (#1547/#1550).
- **`yum_versionlock`'s locklist** carries yum's `# Added lock on <date>` comment (#1708/#1712/#1716).
- **kpg state oracle `#ports`** sees transient guest UDP sockets (#1803 family).
- **`tempfile`'s random name** is counted as a file-tree change by the state oracle
  (#1803/#1812/#2357); `mkstemp` name shapes pinned in `test/integration/tempfile_test.cr`.
- **`cronvar`'s crontab header** embeds staged path + wall clock (#1854, #2160).
- **`async_status: mode: cleanup` deletes its job file under `--check`** (real does too; #1804,
  pinned in `test/unit/async_status_plugin_test.cr`).
- **`kernel_blacklist` creates its file before the check-mode gate** (real does too; #1860).
- **A parallel `gather_facts:` leaves an async job file** named `j<random>.<pid>` and holding the
  host's fact dict (#1808/#1809).
- **Subversion's `.svn/wc.db`** records the fixture repo's random UUID (#1802).
- **apt's live progress meter** (ANSI/CRLF repaints, `Fetched ... in Ns`) differs between runs
  (#1728, #1789); krikri gives raw runs a real `-tt` pty and forwards bytes untouched.
- **dnf's metadata line** carries transfer rate / expiry age (#1762).
- **Real's `ansible_interfaces` order** is PYTHONHASHSEED-dependent, so check-mode templates
  iterating it differ run to run (`arillso.motd`, #2353); krikri lists `/sys/class/net` readdir
  order (stable, #2097).

### Everything else

- **CLI flags are covered by name; all but one are behavioral.** `--help` lists every 2.21.6 flag
  including long aliases. `-M`/`--module-path` is accepted and ignored (compiled modules; kept
  distinct from `--plugin-path`, #1755). `--scp-extra-args` extends scp lines alongside
  `--ssh-common-args`; `--sftp-extra-args` inert; `--flush-cache` behavioral in both CLIs.
  Short forms match Ansible (`-C` check, `-D` diff, `-c` connection — previously `-c` meant check,
  now a deliberate breaking change; `-d` is an extra `--diff` alias).
- **Cloud modules:** only a narrow `amazon.aws`/EC2 slice (`ec2_instance`, `ec2_key`,
  `ec2_security_group`, `ec2_ami_info`, `ec2_vpc_net_info`, `ec2_vpc_subnet_info`,
  `ec2_metadata_facts`, `iam_user_info`, via `plugin_helpers/ec2_api.cr`) + `aws_ec2` inventory.
  Everything else (community.aws, azure, google.cloud, openstack.cloud, community.vmware) is not
  planned.
- **Inventory plugins:** `host_list`, `ini`, `yaml`, `constructed`, `amazon.aws.aws_ec2` are
  implemented; approximations (default hostname order, simpler `constructed` filters, keyed_groups
  dict behavior, `leading_separator`). Custom Python inventory plugins run via
  `python_inventory_runner.cr` on the controller python3; collection inventory plugins are
  unimplemented.
- **Genuinely unimplemented modules reached only in unreachable tasks** (e.g.
  `community.general.clustering.consul.consul_acl`) still differ on "which tasks run".
- Legacy free-form `action: "<templated module> key=val"` is implemented
  (`TaskExecutor#resolve_templated_action`, `ACTION_DIRECTIVE_KEYS`).
- **`docker_*`'s `api_version:` pin** is validated at client construction but not sent; the
  negotiated version is cached for error messages only.
- **`containers.podman.podman_container`** is a full port (#3148).
- **`community.general.zypper`** probe-only (#1850); post-probe work unported.
- **`community.general.osx_defaults`** probe-only (#2238).
- **`community.general.pacman`/`pkgng`** not implemented (unsupported host families).
- **`meta:`** all actions supported (`clear_facts`, `flush_handlers`, `end_host`, `end_play`,
  `clear_host_errors`, `noop`, `refresh_inventory`, `end_batch`, `end_role`, `reset_connection`);
  `end_play`/`clear_host_errors` are global, `end_host` per-host; `refresh_inventory` affects only
  later plays' host loops.
- **Lookups:** `config`/`inventory_hostnames` implemented (query list renders `["a","b"]` where real
  prints Python repr). `win_*` filters irrelevant.
- **`community.crypto`:** implemented for `openssl_dhparam`, `openssh_keypair`,
  `openssl_privatekey`, `openssl_csr`, `openssl_pkcs12` (export/parse), `x509_certificate`
  (selfsigned/ownca) and the info/read-only half; unimplemented: `luks_device`, `acme`/`entrust`,
  `encryption_level: compatibility2022`, CRL/revocation. Built on the `openssl` CLI.
- **`community.general.vdo`** unimplemented (no real role uses it).
- **`gluster.gluster.gluster_volume`** unimplemented (cosmetic task-drop vs skipping recap).
- **`community.general.homebrew_tap`** unimplemented (needs macOS/linuxbrew host); `homebrew`/
  `homebrew_cask` are ported (#2472).
- **`community.general.portage`** unimplemented (Gentoo-only; keeps rc 4, #1359).
- **`ansible.posix.firewalld`** matches default-zone and `permanent`/`immediate`/`offline`
  validation; still unimplemented: bare defaults with no firewalld daemon.

## Plugin key-order probe coverage

`PluginResult#key_order` pins a plugin's key order to `ansible-playbook`'s. Probes were captured on
2.19.11 controllers; re-probing under 2.21.6 is pending (2.21 changed the registered-result wrapper
order, already reproduced by `src/krikri/result_shape.cr`). Probes: `testing/keyorder_probes/kop_*`
compared via `krikri-role-tester keyorder`.

### Verified

- `kop_iptables`, `kop_apt_fail`: real-mutation/failure shapes.
- `kop_docker_build`, `kop_docker_invalidrepo`: buildx gate, CLI lookup, both
  `resolve_repository_name` refusals, byte-identical cold and warm.
- Docker plugins: API failures, container start failures, daemon-unreachable wording (SDK and CLI)
  and `docker_network` `ipam_config` (community.docker 5.2.1 on a podman socket). TCP-unreachable
  wording is a deliberate limit (above).

### Not a gap to close

- `homebrew_tap`, `ovirt_auth`/`redhat_subscription`/`rhsm_*` (macOS-first, or need live oVirt/Red
  Hat entitlement).
- `ec2_*`, `iam_user_info`, `nsupdate` (need an external account neither engine can reach).
- Host noise (apt/dnf output text, per-host keys/UUIDs, snap revisions, mount/systemd ordering).

---

For the fixed-bug history (150+ rounds of real-host benchmarking against production Ansible roles),
see `git log`.
