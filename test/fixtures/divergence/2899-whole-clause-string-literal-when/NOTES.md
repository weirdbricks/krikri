# #2899 - a whole-clause quoted string literal in `when:` passes instead of failing

- Issue: https://github.com/weirdbricks/krikri/issues/2899
- Class: behaviour (exit code and output)

**What diverged.** `when: "'a'"` - a conditional whose entire value is one
quoted string literal - ran the task on krikri (rc 0, `ok=1`) where
ansible-core aborts the play (rc 2, `failed=1`) with

    A 'when' expression failed: Conditional result (True) was derived from
    value of type 'str' at '...:5:13'. Conditionals must have a boolean result.

The literal is a Jinja constant, so the expression's own value is that str,
and 2.19+ type-checks the final value of every conditional. `when: "''"` is
the mirror case: real fails (the `(False)` spelling), krikri skipped.

**Why.** The "entirely one quoted string literal" fast path in
`ConditionalEvaluator#evaluate_measured` returned the literal's Python
truthiness before `#evaluate_truthiness`' strict boolean-type gate ever ran.
The fast path is still needed (it stops `and`/`or`/comparison splitting
slicing on operators inside the quotes, e.g. `changed_when: not
'mariadb_version_check.rc == 0'`), so it now raises the same
`ConditionalBooleanError` under a strict caller. Nested operands (`not
'...'`, an `and`/`or` operand) keep evaluating the literal non-strictly,
which is exactly what real Python's `not`/`and`/`or` do with it.

The same gate covers `until:` and `changed_when:`/`failed_when:` (all
strict callers); the clause-label and origin plumbing then produce real's
`An 'until' expression failed:` / `A 'changed_when' expression failed:`
wording and the clause value's own position with no further change.
