# #3229 - acikogun.winit: undefined LHS `in` a string worded as a conditional failure

- Issue: https://github.com/weirdbricks/krikri/issues/3229
- Role: `acikogun.winit` (ubuntu, round round29966771), `--check` phase
- Class: check-mode output wording gap

**What diverged.** The role's `tasks/go/common.yml` gates its "Install Go"
block on `go_rmt_ver.content not in go_local_ver.stdout | default('notinstalled')`.
In check mode the skipped `uri:` register leaves `go_rmt_ver.content` undefined,
so Jinja's `str.__contains__` receives an Undefined marker and raises Python's
`TypeError: 'in <string>' requires string as left operand, not
UndefinedMarker`. Real ansible treats that TypeError as a RenderExpressionError
and words the task "A 'when' expression failed: Error rendering expression:
...", while krikri's membership evaluator raised UndefinedVariableError, which
every clause boundary wrapped as "Error while evaluating conditional: ...".

**Fix.** The evaluator now raises RenderExpressionError for that TypeError, and
every conditional clause boundary (when:, until:, changed_when:/failed_when:,
assert: that:, constructed groups:) classifies a conditional failure through
the shared `ConditionalEvaluator.conditional_failure_detail` table.

`expected.out` was captured with `bin/krikri-capture-case` from ansible-core
2.21.6 (the corpus's pinned parity target), in `--check` mode (`flags.txt`).
