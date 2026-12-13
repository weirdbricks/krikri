# crimson-knight Crystal fork: trial notes (2026-12-13)

Release tried: [v1.22.3-incremental-11](https://github.com/crimson-knight/crystal/releases/tag/v1.22.3-incremental-11),
compared with stock Crystal 1.22.3, compiling krikri `3c738273a`.

## Exact version tested

The fork is under active development, so retests should note how far it has moved from this.

| | |
|---|---|
| Release / tag | `v1.22.3-incremental-11` |
| Commit | `4dfa742dbdb623b89a1d8f8cd7da0c5df4be90ae` (2026-12-13T09:05:31Z) |
| Annotated tag object | `356e7a566ebd2d528b8e876991ba0af619246d9e` |
| Source branch | `incremental-compilation` |
| Tarball | `crystal-alpha-1.22.3-incremental-11.tar.gz`, 7,292,635 bytes |
| Tarball sha256 | `d407825c860b4df605c75407257ba46421a47e73346e33c499997da677270637` |
| Built with | LLVM 21.1.8, bootstrap Crystal 1.20.0, bdw-gc 8.2.12 |
| `--version` | `Crystal 1.22.3 (2026-11-13)`, which does **not** identify the fork release |
| krikri compiled | `3c738273a` |

## Summary

- **Not a drop-in replacement** for krikri.
- Main binary: compiles with `-Duse_pcre2 -Duse_libyaml`, no code changes.
- Combined plugin binary: needs `-Duse_iconv` too, plus small source fixes (section 3b). The fixes are
  throwaway patches, not committed.
- Biggest daily-development gain: the **build server** (`CRYSTAL_INFER_REUSE=1` with `--incremental`).
  Debug method-body edit 11-17s against 42s on stock. It does not help after a `VERSION` bump (40s).
- Release: plain `--incremental` or plain fork is better than the server. Main binary cold 117-121s
  against stock's 318-326s. After an edit, about 115-180s against 320-333s.
- `--incremental` works with `--release`. No-change rebuilds drop to 2-3s.
- Without the server, `--incremental` barely helps a debug edit (29.5s; fork without it 35.0s).
- Not tried: the test suite, our heaviest development compile.

Both benchmark servers were destroyed after their runs.

## Test machine

- Atlantic.net `C2.16GB` ("compute optimized"), USEAST2, Ubuntu 24.04, 8 vCPUs, 16GB.
- CPU model hidden: "QEMU Virtual CPU version 2.5+", Intel vendor ID, about 2.1GHz, KVM.
- The guest CPU flags lack SSSE3, SSE4 and AVX.
- `cc` 13.3.0, GNU ld 2.42 (no mold).

## Compilers

| | Stock | Fork |
|---|---|---|
| Version string | `Crystal 1.22.3 [3462c0774] (2026-11-13)` | `Crystal 1.22.3 (2026-11-13)` |
| LLVM | 22.1.3 | 21.1.8 |
| Install | official `crystal-1.22.3-1-linux-x86_64.tar.gz` | built from the release tarball |

## Installing the fork

1. The release asset `crystal-alpha-1.22.3-incremental-11.tar.gz`
   (sha256 `d407825c860b4df605c75407257ba46421a47e73346e33c499997da677270637`)
   is **source code**, not a compiled build.
2. The release page only documents Homebrew. The formula in
   `crimson-knight/homebrew-agent-crystal` still pointed at incremental-10.
3. Homebrew could not be installed on this server:
   `Error: Homebrew's x86_64 support on Linux requires a CPU with SSSE3 support!`
   (a Homebrew limit, not a fork bug).
4. Workaround: followed the formula's steps by hand.
   - LLVM 21 from apt.llvm.org, bootstrap with official Crystal 1.20.0.
   - Static bdw-gc 8.2.12 (same cmake options as the formula, its ctest run skipped).
   - `make deps && make llvm_ext && make crystal release=true FLAGS=--no-debug`,
     with `CRYSTAL_CONFIG_LIBRARY_PATH` and `CRYSTAL_CONFIG_PATH` set.
   - This worked. The final compiler build took about 25-30 minutes.

A packaged copy of that build is at
`~/scratch/crystal-fork/crystal-fork-1.22.3-incremental-11-linux-x86_64.tar.gz`
(55M; bundles libLLVM 21 and libgc; run its `crystal` wrapper). Smoke-tested on the server
with `--version` and `eval`. It was later used on the laptop (Debian trixie) for section 3b and built
the combined binary there. The system `/usr/bin/crystal` was left alone.

## Compile failures (candidate bug reports)

### 1. Default regex engine (Mica) rejects lookahead

Default flags, both targets, fails after about 7s:

```
In lib/krikri-jinja/src/krikri_jinja/bigmath.cr:37:21

 37 | mag = mag.sub(/\A0+(?=\d)/, "")
                    ^
Error: invalid regex for the Mica regex engine: lookahead (at 4) is not supported. [...]
build with -Duse_pcre2 to run this pattern on PCRE2. See doc/regex_mica.md for rewrites.
```

This is documented, intentional behavior (`doc/regex_mica.md`), so a feature gap rather than a bug.
The same pattern is also on lines 60 and 127. Other unsupported patterns may exist elsewhere;
the compiler stops at the first. Workaround: `-Duse_pcre2`.

### 2. Default YAML (Mica) lacks `LibYAML` internals

With `-Duse_pcre2`:

```
In src/krikri/yaml_source_map.cr:155:37

 155 | parser = Pointer(Void).malloc(LibYAML::PARSER_SIZE).as(LibYAML::Parser*)
Error: undefined constant LibYAML::PARSER_SIZE
```

krikri binds to libyaml directly here. Workaround: `-Duse_libyaml`.

### 3. `HTTP::Client` TLS context is Beryl, not OpenSSL (first seen; resolved in 3b)

With `-Duse_pcre2 -Duse_libyaml`, combined plugin binary only:

```
In src/krikri/plugin_helpers/http_download.cr:947:29

 947 | tls.verify_mode = OpenSSL::SSL::VerifyMode::NONE
Error: expected argument #1 to 'Crystal::Beryl::TLS::Context::Client#verify_mode=' to be
Crystal::Beryl::TLS::VerifyMode, not LibSSL::VerifyMode
```

Code that edits `client.tls?` with `OpenSSL` types breaks. The benchmark rounds changed no code, so the
combined binary has no fork timings. Section 3b has the cause and the fix.

### 3b. Investigation of the combined binary (later the same day, on the laptop)

**The combined binary builds with the fork** given one more flag and small source fixes.
Done in a throwaway worktree (`~/scratch/crystal-fork/work/wt`); nothing committed.

Flags: `-Duse_pcre2 -Duse_libyaml -Duse_iconv`.

The errors, in the order they surfaced:

1. `HTTP::Client#tls` is always Beryl's context. An `OpenSSL::SSL::Context::Client` must be passed to
   the constructor (`HTTP::Client.new(uri, tls: ctx)`), and is then read back with
   `#openssl_tls_context`. Code that builds the client first and edits `client.tls?` breaks.
   Hit in `plugin_helpers/http_download.cr` and `plugins/uri.cr`.
2. `lib/krikri-docker` `client.cr` (`io_with_tls_hostname_override`) reads `@tls`. **Trap:** fixing only
   the types would leave `@tls` nil for an OpenSSL context and connect without TLS.
3. `plugin_helpers/docker_sdk_error.cr` used `client.tls?` as "is this HTTPS". **It compiles** but
   would report `http`. The fork's `#uses_tls?` is the right question.
4. `undefined fun 'iconv_open' for LibC` (`python_mail_codecs.cr`): needs `-Duse_iconv`.

Patches (both also type-check on stock 1.22.3): `~/scratch/crystal-fork/throwaway.patch` and
`throwaway-krikri-docker.patch` (the second belongs in the `krikri-docker` shard).

Result: fork debug build of the combined binary 29s on the laptop (another LLM was compiling at the
same time, so not a benchmark). `uri` and `get_url` against a local self-signed HTTPS server
(no-verify, verify failure, `ca_path`) behaved the same as a stock build of the same patched source.

Still open:

- Calls that never pass a context (`HTTP::Client.get/post/new` in the `url` lookup, AWS helpers, EC2/IAM
  APIs, inventory plugins, the aws-ssm shard) now run on Beryl. They compile, but error text differs
  in principle and `rescue OpenSSL::SSL::Error` would not catch Beryl errors. Not tested: the one `url`
  lookup probe returned `ok` with empty output on both builds, so it showed nothing. (That empty `ok`
  on a self-signed certificate may be a krikri issue of its own; not checked against Ansible.)
- Docker over TCP+TLS, mail, redis TLS and `authorized_key` over HTTPS: compiled, not run.
- 17 deprecation warnings under the fork's build of the combined binary.

## Method

- Targets: `krikri-playbook.cr` ("main") and the generated `plugins/.fat_plugin_generated.cr`
  ("combined plugins"). Standalone plugins and the other executables were left out.
- Plain `crystal build` (not `build.sh`), one build at a time, one run each.
- Flags: `--link-flags=<fmod_compat.o> --link-flags=-lm`; release adds `--release --no-debug`.
  No strip step.
- Separate `CRYSTAL_CACHE_DIR` per compiler, mode and target.
- **Cold**: empty cache. **No change**: immediate rebuild. **Edit**: rebuild after one line:
  the `VERSION` string (main), or `STDERR.flush` added to `BasePlugin#run_and_capture` (combined).

## Timings (seconds wall, peak RSS in GB)

### Stock 1.22.3

| Target | Cold | No change | Edit |
|---|---|---|---|
| main, debug | 57.1 (3.0) | 37.2 (2.3) | 38.0 (2.4) |
| combined, debug | 78.2 (5.5) | 55.1 (3.3) | 64.7 (4.3) |
| main, release | 318.0 (2.6) | 23.4 (2.3) | 320.0 (2.6) |
| combined, release | 524.4 (3.5) | 34.1 (3.1) | 528.9 (3.5) |

### Fork, `-Duse_pcre2 -Duse_libyaml`

| Target | Cold | No change | Edit |
|---|---|---|---|
| main, debug | 42.2 (1.3) | 34.3 (1.3) | 35.0 (1.3) |
| main, debug, `--incremental` | 48.0 (1.5) | 2.0 (0.2) | 29.5 (1.3) |
| main, release | 120.9 (2.4) | 72.1 (1.7) | 181.9 (2.0) |
| main, release, `--incremental` | 187.1 (3.3) | 3.2 (0.2) | 177.3 (3.0) |
| combined, any | did not compile without source changes (failure 3) | | |

Unexplained, possibly worth a report: without `--incremental`, the fork's release no-change rebuild
(72.1s) is much slower than stock's (23.4s).

Release binary size (main, `--no-debug`, unstripped): stock 11.0MB, fork 15.1MB.

Raw results, per-build logs and the scripts (`bench.sh`, `fork2.sh`, terraform config) are in
`~/scratch/crystal-bench-tf/`.

## Round 2: build server (second `C2.16GB`, same day)

Same compiler build (copied from the saved tarball), main binary only, krikri `3c738273a`, fork
flags `-Duse_pcre2 -Duse_libyaml --incremental`. "Body edit" changes a string inside
`Krikri.version_info` (a method body); "`VERSION` edit" changes the constant. Compare these numbers
with each other only: the edit and the machine differ from round 1. Seconds wall.

| Build | Cold | No change | Body edit (each) | `VERSION` edit |
|---|---|---|---|---|
| debug, stock | 65.4 | 43.2 | 43.2 / 41.6 / 41.6 | 41.4 |
| debug, `--incremental` | 48.4 | 3.4 | 28.7 / 32.4 / 32.0 | 31.2 |
| debug, build server | 107.9 | 10.6 | **10.6 / 17.0 / 16.9** | 40.3 |
| release, stock | 325.9 | 25.5 | 331.5 / 333.8 | not run |
| release, `--incremental` | 116.6 | 2.9 | 115.6 / 112.8 | not run |
| release, build server | 454.6 | 59.5 | 158.2 / 159.2 | not run |

- Every body edit with the server reported `reused: true`, 1 method re-typed, and the new binary
  printed the edited string.
- `VERIFY` run (`CRYSTAL_INFER_REUSE_VERIFY=1`): 63,922 defs checked, **0 differences**
  (verification itself took 22s; that rebuild 38.5s).
- The `VERSION` edit cannot be reused: `version.cr:4 changed outside a method body, and its
  top-level code cannot be typed alone: holds a FileNode`. Our version bump on each fix hits this.
- Costs: cold build much slower (debug 108s vs 48s, release 455s vs 117s), and a resident process
  of about 1.1GB (debug), more in release or after verification.
- Release: the server is worse than plain `--incremental` on every measure.
- Possible bug reports: server release no-change rebuild takes 59.5s (plain `--incremental` 2.9s);
  server cold build overhead.
- The server process shows up as `crystal-alpha build ...`, so `pkill -f internal-infer-server`
  did not stop it after a handover; idle servers stayed resident during the later control runs
  (no CPU use). They exit on their own after `CRYSTAL_INFER_SERVER_IDLE_SECONDS`.
- The `server_rss_kb` column in the raw results is only meaningful on server and verify rows.

Raw results, logs, reports and scripts: `~/scratch/crystal-bench-tf/logs2/`.

## Runtime check

The fork-built main binaries (debug `--incremental`, release, release `--incremental`, and plain
debug) ran a small local playbook (`regex_search`, `to_yaml`) with the same message and recap as
stock. On the laptop, the patched combined binary also passed the HTTPS `uri`/`get_url` checks in
section 3b. The test suite was not run.

## Before filing bugs

- Failures 1-3 are compile errors reproducible from the snippets above, without this server.
- Failures 1, 2, 4 (iconv) and Beryl TLS are documented or deliberate fork defaults with opt-outs, so
  they are not bugs in themselves. The candidate reports are the server timings in round 2 and the fork's
  slow release no-change rebuild without `--incremental`.
- The fork compiler was built by hand, not through the project's Homebrew formula. Say so in reports.

## Next steps (not tested)

- **Build server, beyond round 2**: several source files edited at once, adding methods, spec/test
  entrypoints, long sessions (memory growth), two worktrees at once, server idle expiry.
- **`crystal watch`** (rebuilds on change, incremental by default).
- **The test suite**, our heaviest development compile (`scripts/minitest.sh`): neither compiled nor run.
- **Single test file builds** and `ameba` / the pre-commit `--no-codegen` type check.
- **The combined plugin binary**: fork timings (cold, no change, edit, build server) and a release
  build, using the section 3b patches.
- **Standalone plugins, `krikri-lint`, `krikri-capture-case`, `krikri-ssm-pipe`**: not compiled.
- **Runtime behavior** beyond the small checks above: no suite run, no real-host round, no YAML edge
  cases. For TLS: Beryl-backed calls (`url` lookup, AWS, EC2/IAM, inventory plugins), Docker over TLS,
  mail, redis TLS, `authorized_key`, client certificates and custom ciphers.
- **Fork build of the patched source on stock behavior**: only `--no-codegen` and the HTTPS playbook
  were checked; run the suite before committing any of the patches.
- **Fork defaults**: whether Mica regex and YAML could work if the lookahead patterns and the
  `LibYAML` use were rewritten.
- **`--straight-through`** (mentioned for CI release builds) and `--memory-budget`.
- **Faster hardware**, ideally a CPU with SSSE3/AVX, and more than one run per number. No timings were
  taken on the laptop.
- **mold** as the linker, which we use locally.

## Files kept

| Path | What |
|---|---|
| `~/scratch/crystal-fork/crystal-fork-1.22.3-incremental-11-linux-x86_64.tar.gz` | built fork compiler |
| `~/scratch/crystal-fork/throwaway.patch`, `throwaway-krikri-docker.patch` | section 3b fixes |
| `~/scratch/crystal-fork/work/` | unpacked compiler, caches, test playbooks, and `wt/`, a detached git worktree of this repo (`git worktree remove` when done) |
| `~/scratch/crystal-bench-tf/` | terraform config, scripts, round 1 `logs/`, round 2 `logs2/` |
