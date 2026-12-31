# #3783 - unknown filter/test names inside inline conditional expressions

- Issue: https://github.com/weirdbricks/krikri/issues/3783
- Class: tier 1 (conditional truth) + tier 2 (unknown-name error wording)

## What diverged (live-verified against ansible-core 2.21.6)

Jinja2's compiler pushes a soft frame for the condition and both arms of an
inline conditional expression (`X if C else Y`, `jinja2/compiler.py
visit_CondExpr`). Unknown filter/test names inside it are resolved only when
the selected branch is evaluated:

- An unselected arm's unknown name lets the task pass (`ok:`) in real ansible;
  krikri's compile-time name validation rejected the raw `when:` text up front
  with `Syntax error in expression: No test/filter named ...`.
- A reached name inside an inline conditional fails at render time with the
  soft-frame wording `No test named 'x' found.` / `No filter named 'x' found.`
  (`Error rendering template:` for a task-arg template, `Error rendering
  expression:` for a `when:` clause); krikri reported the compile-time
  `Syntax error in ...: No ... named 'x'.` wording because its hand-rolled
  conditional/evaluator fallback ignored the engine's soft-frame failure.

## Fix

`ConditionalEvaluator`'s compile-time name validation now checks the engine's
expression AST and validates only names outside a conditional expression's soft
frame (`PythonFilterRunner.collect_compile_time_expression_{filter,test}_calls`).
The engine's soft-frame unknown-name failure is translated to real's
render-time wording in `JinjaRenderer#retrying_unknown_filter` (task-arg
templates) and `ConditionalEvaluator.render_engine_template` (`when:` clauses).

## Case

The issue's two unselected-arm `when:` tasks (which must pass) followed by its
reached inline-conditional `msg:` task; `expected.out` is
`bin/krikri-capture-case`'s capture from ansible-core 2.21.6.
