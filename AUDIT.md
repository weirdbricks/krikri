# Audit ledger and rubric

This repo keeps a measurable record of which auditable files were reviewed,
at which version, against which rubric. "Is the codebase audited?" is
`bin/audit_ledger --report`. Coverage is not gated until it reaches 100%;
`--check` gates that the ledger stays in sync with the tree and that audited
rows have not silently changed.

`bin/audit_ledger --sync` is the remedy for every `--check` failure; commit
the regenerated `audit_ledger.tsv`.

## The ledger (`audit_ledger.tsv`)

One row per auditable unit, path-sorted, tab-separated, with a `#`-commented
header:

```
path  kind  group  status  audited_version  audited_commit  content_hash  issues  notes
```

- **kind**: `plugin`, `engine`, `helper`, `executor`, `parser`, `lookup`,
  `filter`, `transport`, `lint-core`, `lint-rule`, `entrypoint`, `script`,
  `test-unit`, `test-integration`, `test-lint`, `divergence-case`.
- **group**: cross-file audit unit, e.g. `module:ini_file`, `engine:vars_context`,
  `corpus:<case>`. `-` when not part of a multi-file unit. One audit pass over
  a group marks every row in it together.
- **status**: `pending` | `audited` | `findings` | `stale` | `skipped`.
  `skipped` carries its reason in `notes`.
- **audited_version**: `VERSION` from `src/krikri/version.cr` when audited.
- **audited_commit**: short git commit at the audit (for `--stale`'s delta).
- **content_hash**: SHA-256 of the file (or, for a fixture directory, of its
  sorted relative paths + contents; for a `live/cases.txt` row, of that line)
  at the audit. This is the drift key; `VERSION` alone bumps constantly.
- **issues**: comma-separated `#N` (krikri repo) or `weirdbricks/krikri-jinja#N` (engine-shard issue); **notes**: one line (`-` when absent).

Units: every hand-written production file, plus `scripts/*.{cr,py,sh}`,
`testing/**/*.{cr,py,sh}`, `test/unit/*.cr`, `test/integration/*.cr`,
`test/lint/*.cr`, every `test/integration/divergence_cases/*.cr`, every
`test/fixtures/divergence/<case>/` directory (except `live/`), and each
non-comment row of `test/fixtures/divergence/live/cases.txt` (unit id
`test/fixtures/divergence/live/cases.txt#<key>`, where the key is the issue number plus a `#2`
occurrence suffix for duplicate issue numbers).

Explicit ignore list (regenerated or vendored, never hand-audited here):

- the six generated `src/krikri/*_data.cr` files from `scripts/gen_*.py`
  (`ansible_config_definitions_data.cr`, `ansible_plugin_config_definitions_data.cr`,
  `builtin_module_names_data.cr`, `collection_runtime_data.cr`,
  `python_identifier_data.cr`, `unicode_names_data.cr`);
- `plugins/.fat_plugin_generated.cr`, `plugins/.action_plugin_generated.cr`;
- `src/krikri/plugin_helpers/python_codecs.cr`;
- `data/*.json`, `lib/`, `bin/`, `.divergence_corpus.*`.

## The tool (`bin/audit_ledger`)

Stdlib-only Crystal, built by `./build.sh`; no compile lock at run time.

- `--sync` — derive units from the tree; add `pending` rows for new files,
  demote `audited`/`findings` rows whose `content_hash` drifted to `stale`,
  remove vanished paths (with a warning when audit metadata is discarded).
  Idempotent; stable row order. Malformed ledger lines need manual repair,
  or `--sync --force` to rebuild from the tree while preserving parseable rows.
- `--auto` — shorthand for `audit 10`: pick and audit the next 10 units
  (same ordering as `--next`; `--kind`, `--model`, `--log-file`, `--dry-run`
  still work).
- `--next N [--kind K]` — next units to audit: kind order (`engine` core →
  `helper` → `plugin` → `lint-rule` → entrypoint/script → tests), then number
  of files referencing the basename (`git grep -l`), then size.
- `--mark PATH --status S [--issues '#N'] [--note '...']` — record
  `content_hash`, `audited_version`, `audited_commit`.
- `--stale` — stale rows with `git log --oneline <audited_commit>..HEAD -- <path>`
  so re-audit is a delta review, not a re-read.
- `--report [--json]` — per-kind coverage (audited+findings / total), stale
  count, open issues. `--json` is the handoff contract (future role-tester
  `audit_triage.cr`).
- `--check` — exit 1 on missing row, dead row, malformed ledger, or an
  `audited`/`findings` row whose hash drifted. Coverage is reported, not gated.
- `audit [N] [--auto] [--kind K] [--model M] [--log-file FILE] [--dry-run]` — launch one
  audit-sweep batch through `crush run --yolo` (default 12 units, model
  `neuralwatt/mimo-v2.6-pro-flex`, medium reasoning effort), passing the skill
  prompt. While the batch runs it polls the ledger and prints one timestamped
  line per unit as it is marked (`[HH:MM:SS] [ 1/12] findings <path> - 2 issues
  (#N, #M)`), a heartbeat every 5 quiet minutes (`done/total marked`, time
  since the last mark, elapsed time, log growth since the last heartbeat and
  how recently the log was written), and a final
  `Audit Complete - X/Y units, Z issues total`. By default the log path mirrors
  the unit under `.crush/logs/audit/<path>.log` (batch log for multiple units);
  `--log-file` overrides it, and `--dry-run` prints the command without running it.

`bin/audit_argspec_gaps [--json]` ranks plugins by documented options from
`data/argspecs.json` that appear nowhere in `plugins/<name>.cr`, and flags
whether a `*_param_coverage_test.cr` exists. Use it to order the plugin phase.

## The rubric

Every audit dimension is checked; "clean" is a valid result and is recorded
in `notes`. Deliberate limits go to `KNOWN_MISSING.md`; open defects become
GitHub issues.

### Parity (behaviour)

Per module: every `data/argspecs.json` option, validation order, choices and
sub-spec rejection, failure wording/`rc`/key order, check mode, result keys,
and every upstream branch implemented or refused with a documented message.
Compare against the pinned ansible-core 2.21.6 and the installed collection
sources, not memory.

Evidence standard: a parity defect's repro transcript must be captured from
**real** ansible-core 2.21.6, never from krikri's own output:

```bash
bin/krikri-capture-case test/fixtures/divergence/<issue>-<slug>
```

landing in `test/fixtures/divergence/<issue>-<slug>/` (`playbook.yml`,
`expected.out`, `NOTES.md`) plus one replay `it` in
`test/integration/divergence_cases/<issue>-<slug>.cr`. Cases that cannot run
in-process go in `test/fixtures/divergence/live/cases.txt` for a real-host
round. Never rewrite `expected.out` to match krikri.

### Code quality

- comment/code drift (the #3390 class): comments describing behaviour the code
  no longer has, or stale version/parity claims;
- swallowed errors and broad rescues, dead branches;
- duplicated helpers that belong in `plugin_helpers/` (the #3315
  `INTERPRETER_FALLBACK` dedup);
- `_`-prefixed spec seams, unvalidated params, hard-coded paths, speculative
  acceptance.

### Security

- argv/shell construction: `src/krikri/shell.cr`, `batch_script.cr`,
  `plugin_helpers/script_command_line.cr`, `raw_command_runner.cr`;
- secret masking / `no_log`: `src/krikri/plugin_helpers/url_mask.cr`,
  `src/krikri/plugin_helpers/heuristic_log_sanitize.cr`,
  `src/krikri/task_executor/result_display.cr`;
- file mode/umask and atomic move: `base_plugin.cr`, `remote_staging.cr`,
  `local_tmp.cr`;
- TLS verification: `plugin_helpers/tls_backend.cr`,
  `plugin_helpers/strict_utf8_response.cr`;
- vault/credential handling: `vault.cr`, `aws_secret_lookup.cr`,
  `ssh_manager.cr`, `ssm_transport.cr`;
- credential-shaped strings over the whole tree: run the
  `.githooks/pre-commit` `SECRET_PATTERNS` scan over all tracked files, not
  just staged added lines (#3099 leaked a PAT into a corpus fixture). Triage
  every hit; intentional test fixture keys are annotated, real credentials are
  rotated and removed.

## Sweep order

1. **Mechanical pass first** (no per-file reading): confirm the unwired gates
   in `.github/workflows/ci.yml` run (`deps_audit.sh --check`, the five
   `gen_*_data.py --check` generators, `minitest_stats.sh`, and
   `bin/audit_ledger --check`); run the existing harnesses
   (`testing/lint/parity.py`, `./build.sh --differential-fuzz` to build
   `bin/differential_fuzz` then run it, `scripts/minitest.sh`); whole-tree secret scan;
   `bin/audit_argspec_gaps` to seed the plugin ranking.
2. **Engine core**: `task_executor/`, `variable_substitutor/`,
   `playbook_parser/`, `argspec_validator.cr`, `plugin_manager/`,
   transports, lookups/filters.
3. **`plugin_helpers/`** — shared by many plugins.
4. **`plugins/`** — ordered by `bin/audit_argspec_gaps`.
5. **`src/krikri_lint/`** — largely mechanical via `testing/lint/parity.py`.
6. **Entrypoints**, `scripts/`, `testing/` scripts.
7. **Tests** last, as an audit of the evidence: every `expected.out`
   provably captured from real 2.21.6, no `must_include` tautologies, no
   over-broad normalization masks in `divergence_transcript.cr`, the
   `live/cases.txt` queue, param-coverage gaps, and which plugins have no
   corpus case (`group` + `--report` rollups).

The repeatable per-batch procedure is `.claude/skills/audit-sweep/SKILL.md`.
