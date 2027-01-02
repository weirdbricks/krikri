---
name: audit-sweep
description: Run a repeatable batch of the krikri codebase audit — pick the next units from audit_ledger.tsv, dispatch read-only subagents against the AUDIT.md rubric (parity vs ansible-core 2.21.6, code quality, security), confirm findings centrally against real ansible-playbook, file one GitHub issue per root cause, and mark ledger rows. Use whenever the user asks to "audit the codebase", "run an audit sweep", "audit the next batch", "work the audit ledger", or asks what is left to audit.
---

# Run an audit sweep

The rubric, ledger format and tool contract live in `AUDIT.md` at the repo
root; read it first. The ledger is `audit_ledger.tsv`; `bin/audit_ledger` is
built by `./build.sh`. A sweep audits and files issues — it **never fixes**;
`work-issues` / `fix-divergence` own fixing.

## 0. Preconditions

- Work from `/home/labros/git_work/krikri` (or the current worktree) with a
  clean `git status`.
- Never start `krikri-role-tester`; never run two sweeps at once.
- Confirmation runs against real `ansible-playbook` stay serial (one at a
  time), never concurrent.
- Before the first sweep on a tree whose rows are all `pending`, do the
  mechanical pass in `AUDIT.md`'s sweep order (gates green, existing harnesses
  run, whole-tree secret scan, `bin/audit_argspec_gaps` ranking).

## 1. Pick the batch

`bin/audit_ledger --auto` (or `bin/audit_ledger audit [N] [--kind K]`) launches
this whole skill in a fresh `crush run`; `--auto` picks the next 10 units. The
manual equivalent starts here:

```bash
bin/audit_ledger --next 12
bin/audit_ledger --next 12 --kind plugin   # when focusing a kind/phase
bin/audit_ledger --stale                    # re-audit drifted rows via their delta
```

The output is one `path<TAB>kind<TAB>group` line per unit. Include every row
sharing a unit's `group` in the same batch so a cross-file group is marked
together.

## 2. Dispatch read-only subagents

One subagent per unit, or one per batch of small units, given:

- the rubric section from `AUDIT.md` that applies to the unit's kind;
- the unit's path (`plugins/<name>.cr`, `src/krikri/...`, a test/corpus case,
  etc.) and its `group` peers;
- the installed real ansible-core 2.21.6 / collection source paths to diff
  against (`python3 -c 'import ansible; ...'`, the collection tree under the
  capture environment), and the instruction to compare code line by line.

Each subagent returns findings in a fixed shape:

```
path:line | dimension (parity|quality|security) | class (one-line root cause) | why (evidence, expected vs actual)
```

Subagents are **read-only**: no builds, no `./build.sh`, no `scripts/minitest.sh`,
no edits — the single-compile-lock rule means one build/suite at a time and
audit reading must not trigger a suite compile.

## 3. Dedupe and confirm centrally

As orchestrator:

1. Dedupe candidates by root cause (the same class in several files is one
   finding).
2. For every parity candidate, first search
   `test/fixtures/divergence/` and `test/integration/divergence_cases/` for a
   case already pinning that shape.
3. Confirm each remaining candidate centrally against **real** ansible-core
   2.21.6 (`script -qec "ansible-playbook …" /dev/null`), never against
   krikri's own output. Drop whatever does not reproduce; a broken upstream
   role or unsupported community module is not a finding.

## 4. File issues

One issue per confirmed root cause — never an umbrella:

- **parity**: label `divergence`, with a fenced minimal repro (and the real
  2.21.6 transcript) and the planned corpus path;
- **quality / security**: label `audit` (create it with
  `gh label create audit` if missing), with `path:line` and concrete reasoning.

Engine-shard findings — a lexer/semantics/hook bug in krikri-jinja itself,
not in krikri's registrations around it (`src/krikri/krikri_jinja_filters.cr`,
`krikri_jinja_lookups.cr`, `src/krikri/variable_substitutor/filter_core.cr` are
krikri files and stay here) —
are filed in **`weirdbricks/krikri-jinja`**, not krikri. File them with
`gh issue create -R weirdbricks/krikri-jinja`, keep the same labels/workflow,
and record the cross-repo reference in the ledger as
`weirdbricks/krikri-jinja#N`.

## 5. Mark the ledger and commit

Mark each row as soon as its unit is confirmed, before moving on to the next
unit — never defer all marking to the end of the batch: `bin/audit_ledger
audit` polls the ledger while the batch runs and reports one line per unit,
so deferred marking makes a healthy run look hung.

```bash
bin/audit_ledger --mark <path> --status audited --note 'clean: ...'
bin/audit_ledger --mark <path> --status findings --issues '#N' --note '...'
```

Statuses are `audited`, `findings` (with the issue), or `skipped` with the
reason in `notes` (a row for a deliberate limit is `skipped` + a
`KNOWN_MISSING.md` entry, not an issue). A root cause confirmed across several
rows marks every sharing row with the same issue number.

When the whole batch is marked, run `bin/audit_ledger --sync` (only if any new
files appeared) and `bin/audit_ledger --check`, then commit the ledger with one
commit per batch. Do not fix anything in the same commit.
