# Logic-mistake audit — krikri + the `just loop-deepseek-no-kpg` chain (2026-12-07)

Scope: `krikri-role-tester` (krikri-loop, fix-issues, triager, compare/mask, runner/scheduler —
everything `just loop-deepseek-no-kpg` drives) and this repo's engine/plugins. Method: 10
parallel read-only deep audits; every HIGH below re-verified at source by hand. Test state
at audit time: krikri 14031 tests green (2 deprecation warnings in test files), role-tester
1622 tests green. Findings are logic errors only (wrong conditions, precedence, state, math);
style/feature gaps excluded.

Severity = impact on loop-driven parity work. Ordered per area.

---

## Re-verification (Crush, 2026-12-07) — read before fixing

Every finding below was independently re-checked at source (krikri, krikri-role-tester, installed
ansible-core 2.21.6, jinja2 3.1.6) via six parallel read-only audits. **All findings are CONFIRMED
as real bugs/divergences except the corrections below.** Ansible-side claims were verified against
the installed ansible-core module sources, not taken on faith.

### Refuted / needs rewording

- **C14 (refuted in part)**: the redirect count is NOT off-by-one — krikri allows exactly 10 hops
  (`MAX_REDIRECTS = 10`, raise at `redirects_left < 0`, uri.cr:66/529), matching urllib's
  `max_redirections = 10` that uri.py's `follow_redirects: urllib2` defers to. Only the over-limit
  failure SHAPE diverges (krikri: status -1 "Request failed: too many redirects"; real: HTTPError
  carrying the redirect status code, e.g. 302, with urllib's "infinite loop" msg). Fix scope:
  shape only, not the budget.
- **D3 (refuted as stated)**: no `File.readable?` exists anywhere in test/; only ONE case is real —
  `sleep 0.2` at test/integration/key_order_sweep6_test.cr:408 (the other grep hit,
  templated_async_test.cr:93, is shell text inside task YAML). One site, not two warnings.
- **F7 (narrowed)**: the created touch file is NOT leaked — `remove_created_touch_target`
  (file.cr:326, 1465-1473) deletes it, mirroring real's unwind. Real divergences: `--check` + a
  malformed timestamp on an ABSENT path reports changed (real fails), and the failure shape
  carries an extra stat block. Drop the "file leak" from the fix scope.
- **A13 (narrowed)**: the over-match is real but does NOT cross newlines — Crystal's regex `.` never
  matches `\n` and neither pattern carries a multiline flag, so the wrong mask is same-line only.
  The TAR_DEST_DIR_SIZE variant is same-line bounded by both a lookahead and `[^\n]`; only the
  X509 pattern needs the `[^{}]*?` bound.

### Confirmed with nuance

- **A16 (parenthetical muddled, code defect real)**: jinja2 3.1.6 parser.py confirms `~` binds
  tighter than `+`/`-` (parse_concat under parse_add), but the example parses as
  `(name ~ '-') + suffix`, which concatenates either way. The krikri defects all check out
  (strict validation before the Crinja fallback, no `~` handling in resolve_plus_operand,
  right-associative split_top_level_minus, and krikri-jinja giving `~` looser precedence at
  parser.cr:803-813). NOTE: the krikri-jinja checkout is `/home/labros/git_work/krikri-jinja`,
  not `../krikri-jinja-engine-registry` as D1 says — fix `~` precedence there.
- **E3 (two halves adjusted)**: min/max on an empty list — real jinja2 returns an Undefined
  ("No aggregated item, sequence was empty"), not a raise; the divergence (silent JSON null) is
  real but the claimed Python behavior is wrong. truthy_string? falsing rendered "false"/"0"
  diverges from Jinja only for genuine string values (the evaluator sees only already-rendered
  strings and cannot tell a real string "false" from a rendered boolean — a deliberate tradeoff
  that is still wrong for real strings). ArraySlicer (`a[0][:2]` silently sliced as `a[0:2]`,
  `[::-1]` returned unreversed) and `.split('')` char-splitting are confirmed exactly as stated.
- **A21 (harness close vs attempt cap)**: real but conditional — the defeat happens only when the
  merge was the second counted attempt; a first-attempt merge gets closed next cycle.
- **A20 (PLAY RECAP)**: the sentence lives in krikri-role-tester's AGENTS.md:84 (this repo's
  AGENTS.md never claims it). "not DIVERGENT" is right; "is BLOCKED" is wrong — both-engines-
  missing-recap yields CLEAN (rc 0) or MATCHED_FAILURE (rc≠0), and BLOCKED only when neither
  engine logged a SUMMARY line at all (summary.cr:228-240).
- **C7/C8 python line refs**: in 2.21.6 the dnf module logic lives in
  `module_utils/_embed/dnf.py`, not `modules/dnf.py` — behavior verified there; the no-match
  "results" entries are appended via the MarkingError handler at _embed/dnf.py:624-627.
- **A12 (tail refusal wording)**: confirmed — pairing is by index with no mid-play banner-mismatch
  detection; the tail case raises "krikri printed a task ansible did not" (extract_repro.cr:287-289).

---

## A. The loop chain (krikri-role-tester)

### A1. HIGH — "Galaxy exhausted" stop is dead code; exhaustion becomes 3 failed cycles then exit
`src/krikri_loop/loop.cr:1500`: `raise Stop.new(...Galaxy exhausted...) if code == 0 && out =~ NO_ROLES_RE`.
The only producer of that message is `auto_mode.cr:590` (`raise CommandError.new("no new
installable roles found")`), and `krikri_role_tester.cr` rescues CommandError → exit **1**.
The `code == 0` conjunct can never hold, so the documented graceful stop is unreachable: once
the Galaxy draw comes up empty (guaranteed eventually for `--no-kpg`, which draws new roles
every cycle), each cycle runs harness/mask/backlog/lint first, then fails, and 3 in a row end
the loop with "3 consecutive failed cycles" instead of the named stop. Also makes
`role_rounds`' "fixing the N root cause(s) found so far" narration (loop.cr:2964, spec-pinned
only via a stub that raises Stop directly) unreachable. Fix: drop `code == 0` (match like the
ACCOUNT_CAP_RE branch directly below it does).

### A2. HIGH — triage dedup never matches a multi-role issue (one role can land on two open issues)
`src/krikri_role_triager/issue_filer.cr:187-189` `covering` matches
`issue.title.starts_with?("#{prefix}#{role}:")`, but `title` (issue_filer.cr:133-137) writes
multi-role issues as `"a.one (+1 more roles): ..."`, which never starts with `"a.one:"`. Every
2+-role issue is invisible to the claim check for **all** of its roles (real-run findings;
`real_run_cover` only shields check-mode ones, issue_filer.cr:97). Consequences: a second
issue is filed for a role already tracked by a multi-role issue (the exact "one role on two
open issues" the code at :64-66 exists to prevent); `comment_new_roles` appends a role to a
second issue; `fixed_since_match?`'s title fallback (:124) has the same gap. Fix: also match
the body's `- Role \`x\` (` line (as `real_run_cover` does), or title prefix followed by `:`
or ` (+`.

### A3. HIGH — engine daemon circuit-breaker is read under a key nothing writes
`src/krikri_role_tester` engine code: `try_daemon_dispatch`/`try_daemon_batch`
(plugin_manager.cr:2673-2675, executor_run_loop.cr:3154-3155) check
`SSHManager.daemon_unavailable?` with a connection signature **without** `ssh_executable`
(and, batch-side, `Passwords.connection` instead of the registry's `password_for`), while
`daemon_send`/`daemon_send_batch` (ssh_manager.cr:880/968) and every failure stamp key on
the signature **with** `ssh_executable`. With `ansible_ssh_executable` set the digests always
differ, so the MAX_DAEMON_FAILURES breaker never trips and each task on such a host pays a
wasted daemon spawn/fallback. Fix: use identical signature inputs on both sides.

### A4. HIGH — run_once register copies from `@hosts.first`, not the elected host
`src/krikri/task_executor/executor_run_loop.cr:1639` (`copy_run_once_register`) reads
`@registered_vars[@hosts.first.name][register_name]?`, but the executor election
(:1113-1118) deliberately elects the first **active** host (`@run_once_elected[task] ||= host.name`).
Whenever the elected host differs (first host unreachable/halted mid-play — routine in
real-host rounds), later hosts copy nothing (register undefined) or a stale same-named value
from an earlier task's register on `@hosts.first`. The file's own comment asserts later hosts
"still pick up whatever it registered". Fix: copy from `@run_once_elected[task]? || @hosts.first.name`.

### A5. HIGH — batched task groups can lose facts from `setup:`/`gather_facts:`/`virt_pool`
`src/krikri/task_batcher.cr:375-379` `produces_ansible_facts?` omits `setup`, `gather_facts`
and `virt_pool` from the fact-publisher list (its sibling `virt_net` is listed). None has an
action plugin (action_plugin_manager.cr ACTION_PLUGINS) or any other `breaks_run?` trigger,
so `setup:` followed by a task reading `ansible_os_family` etc. in a `when:` (a bare-var read,
invisible to `references_register?`) renders the later member against pre-gather values in
the shared SSH batch — the exact `service_facts` divergence class the comment above the list
documents. Fix: add the three names; treat the list as "every plugin whose result carries
ansible_facts".

### A6. MED — step-output reader fibers can crash the loop process, skip the cycle record, orphan a step
`src/krikri_loop/loop.cr:743-765`: pipe reader fibers write the cycle log/console with no
`IO::Error` rescue and no `ensure` around `done.send(nil)`. An ENOSPC/EPIPE during a write
raises inside the fiber (fatal in Crystal) outside `run_cycle`'s rescue/ensure: the
`loop_cycle` row is skipped and the step's `setsid` session is never killed. The repo's own
ENOSPC history (loop.cr:43-45) makes this reachable. Fix: rescue IO::Error per line, `ensure`
the `done.send`.

### A7. MED — `ansible_loop` (loop_control.extended) built from the raw pre-render list
`src/krikri/task_executor/executor_loops.cr:2375`: `ansible_loop_vars(loop_items, idx)` while
the iteration runs over `rendered_items` (rendered + flattened for `with_items:`). Every
other call site passes the rendered list. Consequences: `allitems/nextitem/previtem` expose
unrendered template text; for flattened `with_items:` loops `idx` indexes the flat list while
`length/first/last/revindex` compute against the shorter raw one (`last` never true past the
first raw element, `revindex0` can go negative). Behavior also differs depending on whether
the batch path engaged. Fix: pass `rendered_items`.

### A8. MED — play `vars:` loses to inventory host/group vars for all non-connection keys
`src/krikri/task_executor/executor_vars_context.cr:1456-1457` (`base_context_a_for`) merges
`@play_vars` first, then `host.vars` over it; the partial patch at :315-337 re-applies play
vars only for `CONNECTION_VAR_KEYS + INTERPRETER_VAR_KEYS`, explicitly leaving every other key
inverted vs ansible-core's documented ladder (inventory host/group vars < play vars). A
play-level override of any group-var key silently loses. Fix: merge `host.vars` before
`@play_vars`, drop the key-list patch-up.

### A9. MED — escalation ladder is engine-blind (claude-mode runs); no impact on your crush-first loop
`src/krikri_fix_issues/options.cr:53-59` + `fix_issues/claude.cr:63-67`: in plain claude mode
the ladder escalates to crush models that cannot run, the session silently re-runs the same
model, and the issue is parked with a false "the escalation models failed too" comment. Your
`loop-deepseek-no-kpg` is crush-first (`--claude-model` is a crush model), so unaffected —
but `just loop` started `--claude-first` hits it.

### A10. MED — throttled-attempt spend with no turns/output is dropped from usage totals
`src/krikri_fix_issues/fix_issues/claude.cr:179`: `unless spent.turns == 0 && spent.output == 0`
discards exactly the input-token-only refusal the comment above it says must be counted
(and `verify_rung`, claude.cr:990-994, counts it elsewhere). Undercounts every throttled
attempt in `fix_issue`/`stats.jsonl`. Fix: always add `spent` (or test all fields).

### A11. MED — exit-code-only divergences share one "cleared" class key and get swallowed
`src/krikri_role_triager/signature.cr:38-43`: `class_key` uses only diff lines; a phase that
differs without a `compare_<phase>.diff` (rc-only divergence) becomes `unknown|<phase>|changed`
for **every** such cause. `class_match` merges unrelated ones into one issue, and
`Compare.replay_verdict` (compare.cr:2385-2389) returns `"cleared"` whenever no diff file
exists — so `--confirm-dir` drops a reproduced rc-only divergence from filing and a fix recheck
credits an untested fix with clearing the class. Fix: fall back to the first-task-reason slug
for the key; treat "phase DIFFERENT, no diff file" as not-cleared.

### A12. MED — repro extraction pairs a one-sided mid-stream block with the wrong task
`src/krikri_role_tester/extract_repro.cr:286-306, 361-369`: block pairing is by index; when
one engine printed a block the other did not mid-play, the case is built from the wrong
(ansible-side next) task and can never reproduce — the corpus gets a permanently-green case
(and `krikri-capture-case` would bless it). The same situation at the tail is correctly
refused. Fix: detect banner mismatch at the divergent index and lift the one-sided block or refuse.

### A13. MED — X509 cert-file size/checksum masks can blank a *different* result's values
`src/krikri_role_tester/compare.cr:496-504`: `(/etc/ssl/certs/[^']*'.*?'size': )\d+` — `.*?`
crosses `}`, newlines and whole JSON objects, so a loop-item dump with a cert stat followed by
another entry's `'size'` masks the wrong value, contradicting the mask's own comment. Same
shape (milder) in TAR_DEST_DIR_SIZE (:832-836). Fix: bound the gap (`[^{}]*?`) or key on the
same dict.

### A14. MED — mask-bench catalog prompt is weaker than the deployed gate's
`benchmarks/mask_noise/mammoth.py:148-151` `catalog_text` omits the ORDERINGS block that
`mask_gate.cr:146-156` sends (apt/loop/cargo/fingerprint ordering). The "missed 1 of 81"
numbers quoted in the justfile/mask_gate comments measure a prompt the gate never sends on
exactly the ordering-noise cases. Fix: emit `Compare::ORDERINGS` from `build_mask_cases.cr`'s `catalog()`.

### A15. MED — `when:` list literals comma-split ignoring quotes; list comparison erases element types
`src/krikri/conditional_evaluator.cr:4886-4899` splits `['a,b', 'c']` into three bogus
elements; `:5214-5279` compares both sides as `Array(String)`, so `[1] == ['1']` answers True
where Python says False — contradicting the sibling `ComparisonEvaluator` (type-strict) on the
same condition. Fix: quote/depth-aware split (helpers exist at :2646), compare `Array(JSON::Any)`.

### A16. MED — mixed `~`/`+`/`-` expressions fail with bogus operand errors in the hand-rolled path
`src/krikri/variable_substitutor/expression_evaluator.cr:1113-1150` runs
`validate_plus_operands_strictly` before the Crinja attempt; `resolve_plus_operand` has no `~`
handling, so `{{ name ~ '-' + suffix }}` (valid Jinja: `~` binds tighter) raises
PlusMinusOperandError instead of concatenating. Related: `split_top_level_minus` (:2907)
splits `a - b - c` as `a - (b - c)` in the fallback. Also relayed: **krikri-jinja itself**
(`../krikri-jinja/src/krikri_jinja/parser.cr:803-811`) gives `~` *lower* precedence than `+`/`-`
— opposite of jinja2's parser; sibling-shard bug worth fixing there.

### A17. MED — hand-rolled `int` filter ignores `base=`/`default=`
`src/krikri/filters/filter_dispatch.cr:369-404`: the `when "int"` branch never reads
`filter_args`; `'ff' | int(base=16)` → 0 (should be 255), `'x' | int(default=7)` → 0. It is
the fallback dispatch, so it becomes authoritative whenever Crinja declines. Fix: use
`split_positional_and_kwargs` (as `log(base=...)` at :1404 does) and implement `do_int`.

### A18. MED — fallback `default()` treats defined-empty/None as undefined; `truthy?` falses `"0"`/`"false"`
`src/krikri/filters/filter_values.cr:12-36, 262-281` + `filter_dispatch.cr:145-173`: `'' |
default('x')` → `"x"` where Jinja passes `""` through; `default(x, true)` replaces a defined
string `"false"` (Python truthy). The conditional evaluator already implements the correct
rule (`default_chain_vs_none`), so the two halves contradict each other.

### A19. LOW-MED — `name=version` splitting misses `>=`; `state: absent` ignores version pins (package/apt)
See C2/C10 below (plugin findings) — same root family: spec parsing diverges from apt.py's
`package_split`.

### A20. LOW (docs) — stale contracts
- README.md:168 "`--jobs` is at most 2" (real range 1..3; your recipe passes 3).
- loop.cr:2838-2840 comment "fix-issues works the backlog" vs step-3 `--only` (empty plan = nothing worked).
- loop.cr:457-458 "never in the middle of a cycle" vs `wait_for_quota` runs per mask issue/harness/fix-retry.
- AGENTS.md "recoverable empty-selection stop still logs and continues" — unreachable (A1).
- Justfile `loop-deepseek` "agent compiles now all take the host compile lock" — only fix-issues'
  compiles do; loop's own rebuilds (`mask rebuild`, `tester rebuild`, `rebuild_krikri`) are lockless.
- AGENTS.md's "missing PLAY RECAP on both engines is BLOCKED" is loose wording for SUMMARY (code+spec agree).
- `--tf-mins`/`--slot-offset` help strings state wrong defaults (12/0 are real).

### A21. LOW — assorted
- `queue_file.cr:68-84`: trailing `#` comments (as shown in the README example) hard-fail the run.
- `harness_pass.cr:466-476`: a merged fix whose `gh issue close` fails is defeated by the attempt
  cap next cycle ("needs a human" for an already-landed fix).
- `extract_repro.cr:754-763`: `append_live_case` truncates a header-less `live/cases.txt`.
- `issue_filer.cr:299-305`: `gh issue create` success without a parsed `/issues/N` records
  "filed" with nil number, disabling in-run dedupe for siblings.
- `run_sentinels` (loop.cr:1339-1343): a sentinel run dying before creating its logs dir never
  increments the SENTINEL_RETRIES escape counter — the same slice repeats forever.
- `compare.cr:1808-1812`: FINGERPRINT_DICT sorting only handles Python-repr quotes (JSON form
  keeps nondeterministic order → false DIFFERENT).
- `fix_issues/claude.cr:79-83`: verify-model misattribution in claude mode with a bare
  `--verify-model`; `issue.cr:63-66`: fix scratch `/tmp/krikri-issue-N` not wiped on the
  disproven-claim requeue path (stale repro artifacts).

---

## B. krikri engine — parsing, inventory, execution

### B1. HIGH — inline inventory group vars: wrong precedence AND missing transitive reach
`src/krikri/inventory_parser.cr:1240-1299` `apply_group_vars` merges with `||=` in raw
declaration order (so `[all:vars]`/parent groups beat child groups — opposite of Ansible's
child-over-parent rule, and order-dependent), while the file-based pass
(`apply_group_vars_files_by_depth`, :1140-1149) correctly sorts by depth. Independently: the
"recursively apply child group vars" block reaches only **one** level of children's *direct*
hosts (`group.children` + `child_group.hosts`, no transitive walk), so `[prod:vars]` never
reaches hosts of a grandchild group (`prod:children web`, `web:children web8` → web8's hosts
miss prod's vars entirely; `hosts_in_group` (:101) is transitive, so patterns still match).
Fix: mirror the file pass (sort by depth, leaves first) and apply via `hosts_in_group`.

### B2. HIGH — a YAML-inventory host in two groups becomes two divergent Host objects
`src/krikri/inventory_parser.cr:1009-1033` (`parse_yaml_group`): `Host.new(host_pattern)` is
unconditional and `add_host` clobbers `@hosts[name]`; the INI path correctly reuses the
existing object (:912). Consequences: the first listing's inline vars are lost from the live
host; `get_hosts("web")` returns a stale object while `get_hosts("all")` returns the live one
— same hostname executes with different vars per pattern. Fix: look up and merge like the INI path.

### B3. HIGH — state: latest result drops stdout/stderr/diff/cache_update_time (apt)
`plugins/apt.cr:2434-2439`: `PluginResult.new(changed:, failed:, msg:, key_order: [...])` lists
stdout/stderr/diff/cache keys in `key_order` but passes none of them as values; real apt.py's
install() returns `dict(changed, stdout, stderr, diff)` + cache keys. A role reading `r.stdout`
gets "has no attribute 'stdout'" (the issue-#753 class). Also emits a `msg` real never produces.

### B4. HIGH — state: absent ignores `name=version` pins (apt + package)
`plugins/apt.cr:1943-1949` (same at `package.cr:2699-2703`): removes whenever the name is
installed; real gates on pin-aware `installed_version` (fnmatch vs the pin). `apt: {name:
foo=1.0, state: absent}` with foo 2.0 installed: real keeps it (ok), krikri deletes it (changed).
Fix: only remove when the installed version fnmatches the pin (the install side already has
`version_pin_matches?`).

### B5. HIGH — package:'s real-run apt commands drop every behavioural flag its check-mode twin applies
`plugins/package.cr:2607, 2737, 2855` vs `apt_install_command` (:2207-2241): real runs carry
only dpkg options; `only_upgrade`, `force`, `autoremove`, `allow_change_held_packages`,
`default_release`, Install-Recommends etc. are missing. `package: {state: present,
only_upgrade: true}` on a not-installed package: real skips (ok), krikri installs it. Check
mode simulates the flags, so check and real disagree too. Fix: route real runs through
`apt_install_command` minus `--simulate`, add the only_upgrade skip to `needs_install`.

### B6. MED — `run_once`/loops/handlers edge defects
- executor_loops.cr:2421/2718/3637 vs 2996: per-iteration `task.vars` restore skips `item`
  unconditionally in execution paths but only when `loop_var` is nil in the label path
  (`executor_vars_context.cr:2045` delete + `render_task_vars` skip can leave `item` undefined
  in executed args while the label renders).
- handler_runner.cr:289-308/397-405: backward notification misses `listen:`-topic handlers
  (name-only index) and can run both copies of a duplicated handler name in pass 2.

### B7. MED — plugin result/parsing divergences (see C for full list)
pip venv-before-empty-name ordering (C4), pip check-mode forcereinstall (C5), user `-f`
force flag never passed to userdel (C6), dnf/yum result shapes (C7/C8), `>=` spec operator
(C10), uri redirect budget off-by-one (C14).

### B8. LOW — inventory/host state nits
- `inventory_parser.cr:1024-1029`: YAML `ansible_user`/`ansible_port` strict `as_s`/`as_i`
  crash on legal values (string port, null) where every other path coerces leniently.
- `inventory_parser.cr:508`: `merge_inventory` unconditionally overwrites `port` with nil.
- `ssh_manager.cr:883-906`: `fresh_spawn` "safe to re-execute" fallback can double-run a
  non-idempotent module when the daemon was handshake-proven alive and only the response was lost.

---

## C. krikri plugins (verified against local ansible-core 2.19/2.21 sources)

### C1. (B3) HIGH — apt state:latest result keys — see B3.
### C2. (B4) HIGH — absent ignores version pins — see B4.
### C3. (B5) HIGH — package real-run flags — see B5.
### C4. MED — pip: empty-name no-op runs before virtualenv creation
`plugins/pip.cr:152-153, 308, 987-999`: real creates the venv first and reports
`changed=venv_created` (pip.py:794-797, 871-873); krikri reports ok + warning and leaves no venv.
### C5. MED — pip check mode reports changed for `state: forcereinstall`; real always ok
`plugins/pip.cr:361-365` (pip.py:906-909: only present/absent flip changed).
### C6. MED — `force: true` never reaches `userdel` (`plugins/user.cr:295-296`,
`plugin_helpers/user_state.cr:204-206`); real appends `-f` (user.py:720-728). Wrong
failed/changed verdict when the user has running processes.
### C7. MED — package:'s dnf real-run results use invented msgs and omit `results`/`rc`
`plugins/package.cr:1678-1758, 1883-1887`; real always exits with
`{msg, changed, results: [...], rc}`. Its own check-mode twin already emits the right shape;
`test/unit/package_dnf_absent_mixed_test.cr:95` pins the invented msg.
### C8. MED — dnf:/yum: removals omit "No match for argument: <spec>" results entries
`plugin_helpers/rpm_package.cr:1675-1733` (dnf.py:1082-1085 appends them before resolve).
### C9. MED — apt state:latest with exact `name=version` pin never validated against the cache
`plugins/apt.cr:2105`: real fails early with "no available installation candidate for X=V";
krikri fails differently via apt-get text. The state=present path already does it right (:1612-1643).
### C10. LOW-MED — `name=version` splitting misses the `>=` operator
`plugins/apt.cr:1308-1311`, `package.cr:2121-2124`: real `package_split` splits on `(>?=)`;
`foo>=1.0` becomes name `"foo>"` in krikri.
### C11. LOW-MED — pip version-ambiguity check misfires on null versions/bracketed names
`plugins/pip.cr:178` (compare the correct handling at :299); real's version-conflict error missing.
### C12. LOW-MED — pip state:absent mishandles multi-name lists and crashes on `requirements:`
`plugins/pip.cr:238, 1683-1687`.
### C13. LOW — get_url check-mode attribute-change verdict missing (`plugins/get_url.cr:270-274`).
### C14. LOW — uri redirect budget off-by-one (11 followed vs urllib's 10) and wrong over-limit shape
`plugins/uri.cr:529, 592-595`.

---

## D. Engine-adjacent findings worth a follow-up

1. **krikri-jinja precedence bug (sibling shard)**: `~` binds looser than `+`/`-`
   (`krikri-jinja/src/krikri_jinja/parser.cr:803-811`), opposite of jinja2. Affects the primary
   engine, not just the fallback (A16).
2. **Rerender depth guard drift** — see E1; also `enter_retemplating`'s comment claims
   increment-then-check but the code is check-then-raise, so a cap raise leaks one more
   decrement through `substitute_impl`'s ensure.
3. Test-suite hygiene: 2 deprecation warnings (`File.readable?`, `sleep 0.2`) in
   `test/integration/key_order_sweep6_test.cr` and one other test file — the repo standard is
   warning-free.

---

## E. krikri engine — templating (the recurring-divergence hot spot)

### E1. HIGH — unpaired `exit_retemplating` leaks the recursion-depth counter downward
`src/krikri/variable_substitutor.cr:6490` early-returns marker-less text, while the
method-level `ensure` at :6519-6520 always runs `Rerender.exit_retemplating` — so every plain
text substitution (bare `when:`, `assert that:`, literal params: routine) decrements
`@@retemplating_depth` with no matching enter, and the process-wide counter drifts negative
forever. A genuine mutual-template cycle must then descend `50 + |drift|` nested frames before
`TemplateRecursionError` fires — re-opening the C-stack-overflow/CPU-burn modes the guard
exists to prevent. Verified at source. Fix: pair enter/exit strictly (put the early return
inside the guarded region); make `enter_retemplating` increment-then-check as its own comment
documents.

### E2. MED — see A16/A17/A18 (expression `~`/`+` splitting, `int` base/default, `default()` semantics).
### E3. LOW — `truthy_string?` falses rendered `"false"`/`"none"`/`"0"` (expression_evaluator.cr:557-560);
`min`/`max` on empty list returns nil where Python raises (filter_dispatch.cr:365-368);
ArraySlicer mis-parses `a[0][:2]` and `[::-1]`; `.split('')` splits into chars where Python
raises ValueError. All fallback-path only.

---

## F. krikri plugins — file / copy / template / find / service / stat (verified against local ansible-core 2.19/2.21)

### F1. HIGH — explicit `state: file` on a directory succeeds instead of failing
`plugins/file.cr:907`: real `ensure_file_attributes` fails `"file ({path}) is {prev_state}, cannot
continue"` when the resolved state is not `file`/`hard`; krikri updates the directory and returns
ok. Also wrongly accepts a symlink with `follow: false`. Note `test/integration/file_test.cr:378`
pins the divergent behavior - the test contradicts real.

### F2. HIGH — `state: hard` never applies owner/group/mode/timestamps
`plugins/file.cr:1271`: `handle_hard_link` returns without any attribute application; real
`ensure_hardlink` always runs `set_fs_attributes_if_different` + `update_timestamp_for_file`.
A stale-mode hard link reports ok forever.

### F3. HIGH — `modification_time:`/`access_time:` ignored or mis-gated
`plugins/file.cr:724, 846, 960, 1082`: `update_times` never runs for `state: directory`/`link`/`hard`,
and for `state: file` only when attributes already changed - so `file: {path: /f,
modification_time: 'now'}` on a converged file reports ok and touches nothing (real reports
changed and sets it).

### F4. HIGH — find `use_regex` patterns are unanchored searches; real uses `re.match`
`plugins/find.cr:532`: `basename.matches?(Regex.new(pattern))` matches anywhere (Crystal
`matches?` is a search); `patterns: "foo"` matches `xfoo` in krikri only. Fix: anchor with `\A`
as the `contains` path at :632 already does.

### F5. HIGH — find hidden filter prunes whole hidden subtrees
`plugins/find.cr:523`: `hidden_path?` rejects any entry under a dot component and the inline
comment claims Ansible "never descends into a hidden directory" - wrong for 2.19.11 and 2.21.6;
real filters the basename only and still walks `/a/.git/config`.

### F6. HIGH — template `force: false` + existing dest with equal content diverges
`plugins/template.cr:289` gates the NOOP return on `changed`, so an equal-content run falls to
the `unless changed` attribute reconciliation and can return `changed: true`; real's
`_copy_file` returns the bare `{dest, src, changed: false}` before any checksum for force:false.
(copy.cr gets this right; only template.cr is wrong.)

### F7. HIGH — `state: touch` parses timestamps too late (check-mode inversion, file leak)
`plugins/file.cr:1327, 2502`: real parses both timestamps first; krikri defers, so --check +
malformed timestamp reports changed (real fails), non-check creates the file first and with
`--diff` can leave the created file behind after the error, and the failure shape carries an
extra stat block.

### F8. MED — clear_path_for_link wording/gates and empty-dir force conversion (`file.cr:1194`);
link re-point is non-atomic and link tasks never emit `diff` (`file.cr:1038, 2206`).

### F9. MED — copy dir-symlink entries with `local_follow: false` are non-idempotent
`plugins/copy.cr:1111`: always delete+relink+changed; real reports ok when the link is already
correct (warm runs report changed forever).

### F10. MED — copy/template chown/chmod syscall failures swallowed
`plugins/copy.cr:1641, 1680`: `rescue File::Error -> false`; real basic.py fails
`"chown failed"` on any lchown OSError (file.cr gets this right via AttributeSyscallError).

### F11. MED — service non-systemd divergences
`plugins/service.cr:1006` failure wording matches neither real module (generic service fails
with bare stderr/stdout, and treats upstart's "Job is already running" as success);
`:317` result shape omits `name`/`state`/`enabled` and invents `msg`; `:411` routes fact
`sysvinit`/`openwrt_init` to generic-service semantics instead of the sysvinit module's.

### F12. MED — find `examined`/`msg` (depth/limit) accounting (`find.cr:259`), file
`additional_parameter_handling` missing (`file.cr:196`), link/hard `src` wording and gates
(`file.cr:1153, 1219`).

### F13. LOW — implicit state never resolves to `hard` on nlink>1 (`file.cr:451`); find `size:`
applies to non-regular files (`find.cr:548`); stat `lnk_source` dangling relative link
(`stat.cr:183`); indeterminate SysV status treated as stopped (`service.cr:932`); copy user
`checksum:` not validated on equal-content remote_src (`copy.cr:791`); `now`/`preserve`
case-sensitivity inconsistency (`file.cr:2367 vs 2421`).

---

## Verified-clean areas (no logic bugs found)

- **compare.cr verdict/counter/diff math** (identical rule, recap counters, block pairing,
  class_key line handling), normalize regex anchors, mask application order, sorters — clean
  apart from A13/A14/FINGERPRINT quotes.
- **recompare.cr** tally/flip accounting — clean.
- **Runner/scheduler/auto_mode/stats/prune/versions/placement/sentinel-pool** (role round
  lifecycle: cold/warm sequencing, UNREACHABLE retry, budgets 12/5/30, watchdog, teardown,
  accuracy SQL, keep-N prune math) — clean apart from A21 items.
- **fix-issues core**: IssueRanker, WorktreePool, EngineQuota, gate validation step order,
  merge/push rewind logic, verify verdict precedence, concurrency/lock ordering — clean apart
  from A9/A10/A21.
- **harness.cr routing/attempt counting**, quota/limit math (LimitClock, failover bookkeeping),
  cycle state machine incl. the `--no-kpg` path, recheck/confirm flows, mask land/rollback,
  corpus step — clean apart from A1/A6/sentinels.
- **role_loader** (dependency dedup, cycles, diamond, defaults/vars merge order),
  **argspec_validator** (check-chain order and required_if/required_by semantics),
  **task_batcher** (apart from A5), **plugin_manager** upload/dispatch, **ssh_manager**
  exec/timeout paths, **python_module_runner** search order.
- **executor** until/retries math, loop aggregation/empty loops, handler notify/flush,
  register of skipped/unreachable, recap counters, block rescue/always, include/import
  when-propagation — clean apart from A4/A7/B6.
- **templating** comparison_evaluator (type-strict), short-circuit and/or, is-test dispatch,
  typed `in`, variable lookup walking, regex filters, template_action_plugin newline semantics
  — clean apart from E1/E2/E3.
- **Triager** signature scrubbing, community-module policy (no unsupported-module issue can be
  filed), fold_twins, lint triage, stats SQL — clean apart from A2/A11/A21.

- **file/copy/template plugin cores** (per the plugin audit): file's `path_state`, recurse,
  touch idempotency, absent diff; copy's checksum/idempotency, force:false, backup naming,
  validate gating, atomic-move ladder; template's output_encoding, validate/backup, dest-parent
  handling; find's age/size parsing and contains chunked decode; service's systemd decision
  tree and SysV enable paths; stat's core fields - clean apart from F1-F13.

---

## Recommended fix order (impact on the loop's daily value)

1. A1 (loop lifecycle) + A2 (triage dedup) — cheap, stop wrong loop exits and duplicate issues.
2. A4 + A5 (run_once register, fact batching) — direct per-task divergence sources.
3. B1 + B2 (inventory group vars / YAML host objects) — wrong vars silently change task behavior.
4. E1 (retemplating guard drift) — protects every long run.
5. A11 + A12 (class-key/replay "cleared", repro pairing) — keep the corpus and confirm phase honest.
6. C-group + F-group plugin divergences (apt/package/pip/file/template first: most-used modules
   and the F1/F2/F3 state reporting bugs fail real roles outright).
7. A7/A8 (ansible_loop vars, play-vs-inventory precedence).
