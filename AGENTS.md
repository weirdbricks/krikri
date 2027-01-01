# AGENTS.md

Guidance for AI coding agents (and humans) working in this repo. See the parent
`git_work/AGENTS.md` (or its `CLAUDE.md`, depending on the tool) for the
cross-repo Dirless-workspace picture (this repo is a standalone shard, not
part of that platform).

## What this is

`krikri-playbook` (binary name `krikri-playbook`) is a from-scratch
reimplementation of `ansible-playbook` in Crystal: parses Ansible
playbooks/roles/inventories and executes them, aiming for full
behavioral parity with `ansible-core` - not just "the common
cases work." Two Jinja2/expression evaluators exist side by side: a
hand-rolled `{{ }}` evaluator (`ExpressionEvaluator`/
`ConditionalEvaluator`/`ComparisonEvaluator`/`FilterEngine`, under
`src/krikri/variable_substitutor/`) for plain task-param substitution,
and **krikri-jinja** (`weirdbricks/krikri-jinja`, our own clean-room
Jinja2 engine shard) for real `.j2` template files, `{%`/`{#` block-tag
rendering, and every structured value the hand-rolled evaluator
delegates (`JinjaRenderer#render!`/`#evaluate_value!`,
`TemplateActionPlugin`). The hand-rolled evaluator falls back to /
delegates into krikri-jinja for anything it cannot answer itself, so the
same bug class (most often "recursive re-templating": a variable whose
own value is itself unrendered Jinja) can still surface in either -
when fixing a templating bug, check both.

Ansible's own filters, tests, lookups and `datetime` values are
registered on krikri-jinja's shared default engine in
`krikri_jinja_filters.cr`, `krikri_jinja_lookups.cr` and
`jinja_datetime.cr`; pure JSON-level implementations shared with
`FilterEngine` live in `variable_substitutor/filter_core.cr`. Variables
reach the engine lazily through `JinjaVarResolver` (one name prepared
per first read). An engine-level change (a new hook, a lexer/semantics
fix) goes in the krikri-jinja repo (sibling checkout
`../krikri-jinja`, branch `main`): add a spec, bump its version, tag
`v1.5.N`, push, then bump the `tag:` in this repo's `shard.yml` and
`shards update krikri-jinja`.

krikri has **no runtime dependency on an Ansible installation**: its
module-name resolution, collection release pins and module_utils
deprecation data all come from baked tables under `src/krikri/`
(`builtin_module_names_data.cr`, `collection_runtime_data.cr`, generated
by the two `scripts/gen_*_runtime_data.py` scripts). Nothing in `src/` may
scan an installed ansible-core or `ansible_collections` tree to make a
parity decision - the moving parts live in the generators, which are
dev-time tooling only (see KNOWN_MISSING.md's "krikri's name resolution never
consults an installed ansible-core or collections tree"). A playbook-adjacent
`<playbook_dir>/collections/ansible_collections` tree is play INPUT, not
an install (a round hard-links a role's declared collections beside
`site.yml`), so name resolution may read it. Executing python plugins is
different and still allowed: a role's/playbook's `library/*.py` module, a
collection's python plugin and the `ansible.module_utils` imports those
executed modules resolve come from the environment.

Each Ansible module is its own tiny compiled binary under `plugins/`,
uploaded to and executed on the target host (or run locally for
`ansible_connection=local`). `src/krikri/plugin_manager.cr`
handles upload/dispatch; `src/krikri/task_batcher.cr` groups
sequential tasks into one SSH round trip where safe.

## Licensing

krikri is GPL-3.0-or-later, the same license family as ansible-core,
ansible-lint and yamllint (GPLv3+), so matching them byte for byte, reading
their source for parity work and adopting their short messages and constant
tables is fine. Keep attribution honest: don't claim a clean-room origin for
this codebase (only krikri-jinja is clean-room), and see `NOTICE`. The
library shards (krikri-jinja, krikri-xml, ...) stay MIT; GPL krikri may use them.

## Build & test

```bash
./build.sh                          # builds bin/krikri-playbook + all bin/plugins/* (mtime-skip, safe to always run)
                                     #   also builds bin/audit_ledger and bin/audit_argspec_gaps (small stdlib tools)
./build.sh --release                # only near the end of a work session - slow, not needed for correctness iteration
                                     #   also rebuild --release before any krikri-role-tester round whose
                                     #   *timing* matters: `--version`'s `Build:` line reports debug/release,
                                     #   and a debug binary runs ~1.8x slower wall-clock on identical work -
                                     #   `krikri-role-tester` warns (not refuses) when it detects one, and records
                                     #   the build type, commit and a stale-binary check in the run's `versions.txt`
scripts/minitest.sh                 # the full minitest suite under test/ (6 shard
                                     #   processes by default, 8 fibers each, one shared
                                     #   binary; --shard N / KRIKRI_TEST_SHARDS to change it;
                                     #   parallel-safety rules below)
scripts/minitest.sh -- -p 4         # same suite on 4 worker fibers per shard
scripts/minitest.sh test/unit/foo_test.cr   # one file
scripts/minitest.sh -- -n /pattern/ # a subset by test-name regex
scripts/minitest_stats.sh           # slowest tests, shard imbalance for 2/4/6/8
                                     #   shards, recent run history; --publish refreshes
                                     #   the tracked weight baseline + history
scripts/db_tests.sh                 # live PostgreSQL/MySQL suites against throwaway
                                     #   podman containers (the ones that otherwise
                                     #   skip silently when no server is listening):
                                     #   postgres :15432, mysql :33306, mariadb :33307,
                                     #   mysql native-password :33308, torn down after
scripts/deps_audit.sh               # pinned shard versions vs newest upstream tags;
                                     #   --check exits 1 when a tag/version pin is behind
bin/audit_ledger --report           # audit coverage ledger (AUDIT.md): per-kind coverage,
                                     #   --next N [--kind K], --stale, --check, --sync, --mark,
                                     #   audit [N] (runs the audit-sweep skill through crush run)
bin/audit_argspec_gaps              # plugin ranking by untouched data/argspecs.json options
python3 scripts/gen_builtin_runtime_data.py --check
                                     # baked ansible-core name/redirect tables vs the
                                     #   installed package; regenerate after a target bump
python3 scripts/gen_collection_runtime_data.py --check
                                     # baked collection routing/version/action-plugin/
                                     #   deprecation tables vs the capture environment
python3 scripts/gen_ansible_config_definitions.py --check
                                     # baked ansible-core global + plugin-scoped config
                                     #   definitions vs the installed package
python3 scripts/gen_python_identifier_data.py --check
                                     # baked Python str.isidentifier() ranges vs this
                                     #   Python's unicodedata (regex group-name parity)
python3 scripts/gen_unicode_names_data.py --check
                                     # baked \N{NAME} table vs this Python's unicodedata/
                                     #   NameAliases data (replace/lineinfile pattern parity)
ameba                               # lint
```

**CI runs all of this inside its own container** (`.github/ci/`: Debian 13
with systemd, a uid 1000 user, rootless podman), because the corpus and many
specs pin what real ansible printed on a Debian 13 controller. A new spec or
case that depends on something the host has (a python library, a binary, a
virtualization fact) must be given it in `.github/ci/Containerfile` or pinned in
the case. `.github/ci/README.md` says how to reproduce a CI failure locally.

**Audit coverage** is tracked in `audit_ledger.tsv` against the rubric in
`AUDIT.md`; the repeatable batch procedure is the `audit-sweep` skill
(`.claude/skills/audit-sweep/SKILL.md`), and `bin/audit_ledger --check` gates
the ledger in CI.

**ameba must always be clean and the compiler warning-free (deprecations included), no exceptions.** The tracked `.githooks/pre-commit` runs ameba over the whole repo and a `crystal build --no-codegen --warnings all --exclude-warnings lib --error-on-warnings` type check of every entry point; enable it once per clone with `git config core.hooksPath .githooks`. Commits that touch no Crystal or shard files skip the Crystal gate, but every commit's staged added lines are scanned for credential-shaped strings (tokens, private keys): one leaked GitLab PAT in a corpus fixture (#3099) made GitHub push protection block every later push of it. The type check only sees code something uses, so an unused method can still hide a deprecation until it is called.

**Put `mold` on `PATH`**: Crystal links via `cc` and, with no flags or
code changes on our side, prefers `mold`/`ld.lld` when one is found
(`use_modern_linker` in the compiler). Measured on this tree (Crystal
1.22.2, mold 2.37.1): warm `krikri-playbook` link 2.2s -> 0.7s (build
12.5s -> 10.5s), whole-suite test binary link 12.0s -> 2.3s (40.8s ->
29.7s), fat plugin 3.5s -> 1.5s. `./build.sh` total barely moves
(~38s either way) because its long pole is the standalone plugin
builds, not linking. A user-local install is enough (no root):
download the static `mold-<ver>-x86_64-linux.tar.gz` release, put
`mold` and `ld.mold` in `~/.local/bin`; removing them reverts to `ld`.

**Test framework**: the whole suite is
[minitest.cr](https://github.com/ysbaddaden/minitest.cr) under `test/`
(`unit/`, `integration/`, `lint/`; `describe`/`it` with
`must_equal`/`assert_*`). Minitest randomizes test order by default, so
tests must not depend on each other. Minitest has no per-file discovery,
so `scripts/minitest.sh` globs `test/**/*_test.cr` into a generated
entrypoint (`.minitest_all.cr`, gitignored), builds one hash-gated binary
(`.minitest_all.bin`), and runs it; passing a single existing file to the
script runs that file directly, and anything after `--` goes to
`Minitest.run`.

**Full-suite sharding is per TEST, on one shared binary**: every shard process
runs the same `.minitest_all.bin` and takes its share through
`MINITEST_SLICE_MAP` (`Minitest::Slice` in our minitest fork,
applied when tests are collected), so changing the shard count costs no compile. The
assignment comes from `scripts/minitest_stats.sh` using measured per-test
seconds; a test it has never measured is hashed onto a shard rather than
skipped. Splitting by FILE (the old scheme, one compiled binary per shard) could
never balance - one file's tests all landed on one shard, and a single file once
weighed more than a sixth of the suite - and N concurrent ~2.4GB compiles is
what made a shard count above two unsafe on a 16GB box. Keep `-p` at 8: more
fibers per shard are on one OS thread, and `-p 24` was measured turning the
plugin watchdog's starvation into "hung for 180s and was killed" failures. Per-run
wall/build/failure numbers land in the gitignored `.minitest_runs.tsv`;
`scripts/minitest_stats.sh --publish` promotes the newest line into
`test/minitest_runs.tsv` and refreshes `test/minitest_weights.tsv`.

**One compile-or-suite at a time on this host**: full-suite runs and single-file
runs (`crystal run` of one test file is a full compile too) hold the host compile lock
`${KRIKRI_COMPILE_LOCK:-$HOME/.cache/krikri-compile.lock}` across the suite
build AND the run, waiting for it if something else holds it. `./build.sh` takes that
lock lazily, just before its first `crystal build` (an up-to-date no-op build never
waits); a caller that already holds the lock and runs `./build.sh` sets
`KRIKRI_COMPILE_LOCK_HELD=1` on build.sh's environment only, never exported. Stacked
crystal compilers (a second suite, or krikri-role-tester's fix-issues
builds and quick suites, which take the same lock) OOM'd the desktop;
build the same discipline into anything that compiles or runs the suite
unattended. (A sharded run is one compile, not one per shard.)

**Inside that lock, a full-suite run overlaps `./build.sh` with the suite
compile** when `bin/` is stale (they write disjoint files): ~47s instead of
26s + 38s after a src edit, combined peak ~7.3GB. It falls back to running
them in sequence below `KRIKRI_OVERLAP_MIN_MB` (default 10000) of
MemAvailable, or with `KRIKRI_OVERLAP_BUILD=0`. The run's `build Ns` figure
covers both.

**Why some suite builds take ~55s instead of ~38s**: Crystal's incremental
codegen reuses an object file only if its IR is byte-identical, and every
type's ID comes from a depth-first numbering of the whole type tree
(`compiler/crystal/codegen/llvm_id.cr`). A body-only edit in src rewrites 1
of ~6600 objects; adding an `it` rewrote ~2000 and a new `describe` ~4000
(a new type, or a new generic instance some test code creates, shifts the ID
of every later type, and each spec class's object embeds its own). That is a
compiler limit, not something to chase in this repo; `--threads 16` did not
speed up the resulting mass recompile either (measured 2026-11-27).

**Live docker tests are off by default**: the `docker_compose_v2` and
`docker_container published_ports` tests bring real podman/compose projects up (~135s of a
~230s suite) and skip unless `KRIKRI_DOCKER_TESTS=1`. CI always sets it;
`krikri-fix-issues` sets it when a fix touches docker code. Run them locally with
`KRIKRI_DOCKER_TESTS=1 scripts/minitest.sh`.

**Live database tests are opt-in too, and skip silently**: `postgresql_live_test.cr`,
`postgresql_privs_live_test.cr` and `mysql_auth_test.cr` skip themselves when no
server is listening on 127.0.0.1:15432 / :33306, so the normal suite never exercises a
real driver. Use `scripts/db_tests.sh` (podman) before and after any change to the
mysql/pg helpers, a driver pin, or the TLS parameters; it fails instead of skipping.

**Hang diagnosis on a parallel run**: a shard that stops making progress is
hung, not slow, so `scripts/minitest.sh` follows two per-shard signals and,
only when BOTH have been still for `KRIKRI_STALL_SECONDS` (default 180; 600
when `KRIKRI_SLOW_TESTS=1`), dumps that shard's process tree, every OS
thread's `wchan` and stacks (`eu-stack`, else `gdb`) to
`<run dir>-stall-shard_<N>.txt` and kills the shard subtree so the run fails
in minutes instead of waiting out `MINITEST_TIMEOUT` (600s). The signals are
bytes appended to the shard log and completed-test records appended to that
shard's own `MINITEST_TIMINGS` file, because log growth alone is not liveness:
the shard log is a file, so Crystal's STDOUT is block buffered there, and
minitest's normal progress output is one character per test with no newline -
a healthy shard can therefore print nothing for minutes (issue #2842: 3
default runs out of 3 killed a shard while 6-8 tests were in flight). A
completion proves the shard's event loop and fibers are alive: starvation
behind an `exclusive!` holder keeps recording completions, a deadlock records
none. A whole-suite run merges the per-shard records back into
`MINITEST_TIMINGS` afterwards. The report survives the run's TMPDIR cleanup
and includes the shard's last completed tests; check there first when a run
reports `stalled`. Independently, each test process reports every test that
has been running longer than `KRIKRI_TEST_STALL_SECONDS` (default 90) as `test:
still running after Ns ...: <describe>#<test>` in its shard log - that names
the culprit whenever the event loop is still alive. Set
`KRIKRI_NO_STALL_WATCHDOG=1` for a run that legitimately records no
completions and prints nothing for minutes. Every playbook the suite spawns
is also bounded: `KRIKRI_PLAYBOOK_DEADLINE_SECONDS` (exported by the runner,
default 120) makes `krikri-playbook` report its own process tree, kill
everything it spawned and exit 124 when a run outlives it, so a single stuck
spec fails with the playbook named instead of freezing the shard (a spec's
`Process.run` waits for the child AND for every holder of its captured
pipes, and nothing else bounds a wedged local plugin).

**Parallel-safety rules** (required for `-- -p N`). The generic test-runner
machinery lives in our minitest fork, `weirdbricks/minitest.cr` (`serial!`,
`exclusive!`, `shard_together!`, slicing, `MINITEST_TIMINGS`, the stall
watchdog, strict `it` names, chaining `before_each`/`after_each`,
`assert_raises_message`; see its README): change it there, tag, and bump the
`tag:` in `shard.yml`. `test/minitest_helper.cr` keeps only krikri's own
helpers. The rules:
- Per-test scratch space comes from `PluginSpecHelper.tmp_path` - a
  private subtree under `test/tmp/p/<nonce>`, scoped by the `run_one`
  hook to the running test's fiber.
- Tests that touch `ENV` or other process-wide state call `serial!` in
  their `describe` body: they then serialize on
  `Minitest::Gate::STATE_MUTEX` (aliased as `PluginSpecHelper::STATE_MUTEX`)
  across setup, body AND teardown, and
  before_each/after_each ENV pinning is covered too. Helpers that need
  the same guarantee take that mutex themselves (it is reentrant).
- `serial!` only serializes serial-vs-serial: a concurrently running
  non-serial test keeps executing straight through a serial test's
  window. If that window disturbs state OTHER tests read without
  opting in (a fixture that re-points `ANSIBLE_COLLECTIONS_PATH` and
  resets a memo every in-process parse consults - the retired
  `CollectionIndex` fixture scan was the example), the describe calls
  `exclusive!` instead:
  it runs with the whole process quiesced - no other test's
  setup/body/teardown overlaps it. Costs the process's other worker
  fibers for the window, so it is for genuinely process-visible
  mutations only. Exclusive suites are scheduled before everything else.
- A describe whose tests all inspect ONE memoized expensive fixture (a
  single playbook run, like `unsafe_data_test.cr`'s matrix describes)
  calls `shard_together!`: full-suite slicing then keeps all its tests on
  one shard instead of every shard re-running the fixture.
- `PluginSpecHelper.run`/`run_raw` accept `chdir:`,
  `before_input:` and `umask:` parameters - use them instead of doing it
  yourself: never `Dir.cd` the suite process, never `LibC.umask` the
  suite process (umask is process-wide and leaks across workers), and
  never make process-wide ENV changes outside a `serial!` test.
- When draining a child process's stdout, drain to EOF BEFORE
  `Process#wait` (see `run_plugin_with_timeout`): `#wait` closes the
  process's pipes, so a drain fiber still reading dies on "Closed
  stream" and the test hangs or sees truncated output. Never
  `LibC.close` an fd an IO object wraps - its GC finalizer closes the
  (by then reused) fd number again.
- Every `it` needs a name unique within its `describe` (and top-level
  `describe` subjects must be unique across `test/`): minitest turns
  names into methods, so a bare `it { }` or a duplicate would silently
  replace a sibling - the fork makes both a compile error.

**Always run `./build.sh`**, never a bare `crystal build krikri-playbook.cr` alone, before trusting a
"still broken" result against a real host - plugin binaries compile separately from the main
executable and a manual build of just one leaves the other stale.

**TLS backend (OpenSSL; Beryl is opt-in only).** Every
`HTTP::Client` call (and HTTPDownload's raw TLS socket) goes through
`src/krikri/plugin_helpers/tls_backend.cr`; never rely on the compiler's
HTTP::Client default. Direct OpenSSL sockets (mail, redis, the SSM data
channel) and URLPreflight's libssl validation stay OpenSSL and compile on
both compilers. Stock Crystal 1.22 uses OpenSSL, and so does the Crimson
Knight fork `v1.22.3-incremental-11` as built locally (the OpenSSL build);
official GitHub releases also pin it with `--openssl` in `release.yml`. That
fork can alternatively be built with its Beryl TLS backend; krikri only picks
Beryl if the compiler is a Beryl-default fork built without `-Duse_openssl`.
Normally you opt in explicitly with `-Duse_beryl` (requires a Beryl-enabled
fork; a clear compile error otherwise), while `-Duse_openssl` forces OpenSSL
(including on a Beryl-default fork). `./build.sh --openssl|--beryl` passes the
flags; the fork also needs
`CRYSTAL_EXTRA_FLAGS="-Duse_pcre2 -Duse_libyaml -Duse_iconv"`.
`build.sh` keys the per-target caches on `CRYSTAL_COMPILER_TAG` (resolved
compiler path, full `--version`, exec/library paths) and bakes it into the
binaries at compile time - `krikri-playbook --build-details` answers the
commit, flavor, linkage, TLS backend and flags a binary was built with as
JSON, which replaced the old deprecated `bin/.build-stamp` sidecar (bin/ is
its own stamp) - so swapping stock/Beryl/OpenSSL builds forces a rebuild
instead of reusing the previous compiler's output. Beryl is TLS
1.3 only, so OpenSSL cipher strings only map TLS 1.3 suites and Beryl has no
TLS 1.2 renegotiation toggle. `src/krikri/plugin_helpers/docker_client.cr`
carries a temporary override for `weirdbricks/krikri-docker#1`
(`io_with_tls_hostname_override`); drop it when the shard release ships the fix.

**Adding a new plugin** (e.g. a new module) needs registering in *two* places:
1. `plugins/<name>.cr` - the plugin itself (see any existing one for the `BasePlugin` pattern).
2. `src/krikri/module_registry.cr`'s `AVAILABLE_PLUGINS` set - module-name dispatch.

`build.sh` auto-discovers plugins from `plugins/*.cr`, so the old third-place
registration (and its past sync drift, e.g. the `apt_key` omission) is gone.

**Test-suite environment notes** (moved here from `KNOWN_MISSING.md`):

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

**Test-environment notes: output that is nondeterministic by nature** (not krikri gaps; harness
masks/oracle normalisation notes):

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

## Versioning and releases

krikri uses traditional releases: `src/krikri/version.cr`'s `VERSION` (kept equal to
`shard.yml`'s `version`) is NOT bumped per commit. It changes only in a release commit that
cuts a new version - bump both files together, update `README.md`'s version badge, then
push a `v<VERSION>` tag to trigger `release.yml`.

`1.0.0` is gated on measured parity, not on a feature list: bump to it only once
`krikri-role-tester`'s `just accuracy` (its `queries/accuracy.sql` over the stats db) shows
full-fleet accuracy - `(CLEAN + MATCHED_FAILURE) / scored` on the `discovery` series, so agent
reruns and fixed panels stay out - at or above 97% for a full week. The gate reads the aggregate of a
rolling 7-day window of full-fleet rounds, never one run or one day: a single high-scoring run cannot
unlock it, and a week whose aggregate sits below 97% keeps the gate shut until a later window holds.

## The real-host benchmark-round workflow

This is the primary way bugs get found - unit tests alone (6000+) have never been enough; every real
round against a production Ansible role finds more. Read `KNOWN_MISSING.md`'s own intro and skim the open
[GitHub issues](https://github.com/weirdbricks/krikri/issues) (`gh issue list`) before starting a round.

Rounds are driven by **`krikri-role-tester`** (sibling repo,
`../krikri-role-tester`), a Crystal app that replaced the old shell drivers
(and the various `~/scratch/bench/run_role*.sh` scripts). Read its own `README.md` first - it
covers the queue-file format, the scheduler model, results layout, and both
backends in detail. The summary below is only what's specific to using it
from this repo.

**The user runs `krikri-role-tester` themselves; Claude never starts it** (it
provisions real servers, and babysitting it burned tokens). Claude's part
starts from the results directory the user hands over - the `triage-round`
skill's first step is to ask for it, and it documents the layout.

1. **Check earlier `logs___*` directories and open issues** for a role shortlist - avoids
   re-discovering Galaxy-404s
   (`geerlingguy.mongodb`/`.consul`/`.golang` don't exist anymore) or re-verifying roles
   already recorded with a verdict.

2. **Batch phase (run by the user):** rebuild `bin/krikri-playbook --release` first (the
   run records the binary's version and commit in `versions.txt`, and flags a binary older
   than its checkout's HEAD), then either let the tool pick new roles or re-run a list:

       ../krikri-role-tester/bin/krikri-role-tester --auto-mode --roles=600       # new roles from Galaxy
       ../krikri-role-tester/bin/krikri-role-tester --auto-mode --queue roles.txt # re-run specific roles

   `--auto-mode` skips roles already in an earlier `logs___*` dir, drops Galaxy 404s before
   provisioning, splits ubuntu/rocky 50-50, and writes
   everything to a fresh `logs___<epoch>/<role>/`. It is Atlantic.net only; the account's
   server cap is 25 with 2 reserved for Dirless, so `--atlantic-hosts` defaults to 22
   (11 role pairs) - lower it if another batch is running. Each role has staged time
   budgets (terraform 5m, ssh 5m, cold+warm 30m) and a watchdog kills silent rounds.
   Per role it runs cold + warm on both engines and compares exit codes, per-task results
   and raw output byte for byte (`compare`, `compare.txt`, `compare_<phase>.diff`) besides
   the PLAY RECAP counters (`SUMMARY|` lines). It also handles the known plugin-upload
   UNREACHABLE race (same-host retry, up to 3) itself - see its README. Do **not** make
   engine code changes during this phase.
   - Any divergence still needs a minimal repro confirmed against `ansible-playbook` (not
     assumed) before treating it as a krikri-playbook bug - plenty of "bugs" turn out to be broken
     upstream repos, missing Galaxy roles, or role-side gaps (e.g. `php-mysql`'s own repo ships no
     `vars/Debian.yml` at all) that affect Ansible identically.
   - **Coverage bar: 100% for core (`ansible.builtin`) modules, 100% for community modules krikri
     has deliberately chosen to support, and zero obligation for every other community module.**
     A divergence whose root cause is an unsupported community module doesn't count - not a bug to
     fix, not an open gap to log, not scope at all - regardless of whether the cause is a missing
     module (`COMMUNITY_MODULE_MISSING` in `krikri-role-tester`'s own classification) or a
     behavioral quirk in one it partially implements. Check whether the responsible module is core
     or on the supported list before spending investigation time on a divergence.

3. **Triage:** start from `<logs___dir>/report.txt` (one line per role, with a
   `bytes=IDENTICAL|DIFFERENT` suffix). Roles that are `bytes=IDENTICAL` need no reading.
   For the rest, read `<role>/compare.txt`, then `compare_<phase>.diff`, then the `.out`
   files around the named task. Then dedupe the collected divergences - if two or more
   roles hit the same root cause, that's one fix to make, not two. A difference in output
   *text* is a real krikri gap at the parity tiers that matter (behaviour; structured output
   like `Origin:` error context, `no_log` censoring, recap counters); the cosmetic warning
   tier (deprecation/warning text, order, dedup) is best-effort and not a divergence to file -
   see KNOWN_MISSING.md's tier note. Neither kind is something to mask; masks
   (`Compare::MASKS` in krikri-role-tester) are only for output that can never
   be identical. The `triage-round` skill walks through this and files GitHub issues for the confirmed root causes; the `work-issues` skill then picks issues to fix.

4. **Fix phase (serial):** apply fixes one at a time against the unit tests (concurrent edits to
   the same evaluator/plugin code aren't safe to parallelize even though the discovery phase is).
   A fix isn't done until its repro is a divergence-corpus case under
   `test/fixtures/divergence/<issue>-<slug>/`: the round's failing task YAML copied verbatim,
   `NOTES.md` with the issue link, `expected.out` captured from pinned real ansible-core 2.21.6
   (a case asserting krikri's own output as "expected" is wrong). The replay test
   (`test/integration/divergence_corpus_test.cr`, with the replay `it` of each case in
   its own file under `test/integration/divergence_cases/`) compares exactly, so extra output fails like
   missing output. Real package/service/crontab/pip mutation can't run in-process: those go in
   `test/fixtures/divergence/live/cases.txt` for a real-host round, and only a repro truly
   inexpressible there gets a plain regression test instead. Run the full `scripts/minitest.sh`
   suite (defaults to 8 worker fibers) and `./build.sh`.

5. **Confirm phase:** ask the user to re-run *only* the roles that diverged
   (`../krikri-role-tester/bin/krikri-role-tester --auto-mode --queue <file>`, queue lines copied from the old
   `queue.txt`) against the rebuilt binary, and triage the new directory, before considering
   any fix done. `versions.txt` shows which krikri commit the re-run used.

6. If a deliberate limit was decided, update `KNOWN_MISSING.md`; open/close GitHub issues for gaps
   (`Fixes #N` in the fixing commit, `gh issue create` for a confirmed unfixed divergence),
   covering the whole batch at once rather than per-pair.

7. If a run was SIGKILLed, the user runs `../krikri-role-tester/bin/krikri-role-tester sweep <logs___dir>` (and
   `cleanup-orphans <logs___dir>`) to find rounds whose `run.log` never reached `DONE` and tear
   down their leftover terraform state / servers.

## Local VM test hosts

The local Kata VM backend was retired on 2026-09-12 (not enough value for
the reliability cost; `ctr` could hang with no escaping timeout) and its
harness has been removed. Use Atlantic.net for rounds needing a real kernel
(`sysctl:`/`os_hardening`, `modprobe`, netfilter, filesystem modules); for
plain systemd, `podman run --systemd=always` remains sufficient.

## Credentials for the benchmark workflow

See `CLAUDE.local.md` (gitignored, not part of this public repo) for where the
Atlantic.net API keys used in the real-host benchmark workflow come from.

## Docs that must stay in sync

- **GitHub issues** - open gaps: defects with an unknown or unfinished fix. File one per root cause
  (label `divergence`/`bug`; `tracking` for long-running verification coverage), close with
  `Fixes #N`. No per-round narrative anywhere: it lives in `git log`.
- `test/fixtures/divergence/` - the divergence regression corpus: one `<issue>-<slug>/` directory per
  fixed divergence (real-role task YAML, real-ansible `expected.out` from pinned ansible-core 2.21.6,
  `NOTES.md`), plus `live/cases.txt` for the cases the in-process suite can't run. A fix lands with its
  case; a case's expected transcript is never rewritten to match krikri's own output.
- `KNOWN_MISSING.md` - **Deliberate limits** only: decisions already made, with the reasoning attached.
  An item that turns out to be a defect becomes an issue and is deleted
  from here.
- `audit_ledger.tsv` - the per-file audit coverage ledger (`AUDIT.md` has the rubric). Regenerate
  with `bin/audit_ledger --sync` after adding/removing files or marking an audit; `--check` gates it.
- `README.md` - version badge kept current at release; no "Recent changes" section (removed - round
  history lives in `git log`, not here). The README leads with "What is krikri"/"How this differs from
  Ansible"/"Performance" rather than round history - those sections should stay
  current-state-focused, not accumulate a changelog.

Don't let these drift from `git log`/reality - they're the first thing a new session (or this one,
next time) reads to avoid re-deriving context that already exists.
