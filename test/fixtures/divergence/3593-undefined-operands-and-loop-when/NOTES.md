# #3593 - undefined operands, undefined-tolerant filters, and loops with a false when

- Issue: https://github.com/weirdbricks/krikri/issues/3593
- Task: filter chains and comparisons with undefined operands/lazy containers,
  undefined-tolerant filters whose result is an undefined marker, a false
  `when:` on an undefined/non-list loop source, and unary minus in filter chains
- Class: tier 1 behaviour (silently wrong value or skipped/failed task instead
  of the expression's real result or message)

**What diverged.** A filter call did not implement ansible's marker semantics:
a filter that is not `accept_args_markers` returns the first undefined marker
among its arguments, and a marker consumed inside a filter becomes its result,
so `| default(...)` can rescue it and a bare rendering fails with the missing
name. The hand-rolled `abs`/`sum` filters coerced non-numbers to 0.0. A
`map(attribute=...) | list` over a missing attribute returned a list with a
placeholder instead of the undefined marker, ordering comparisons between
lists and numbers did not fail, unary minus operands resolved to None, loop
sources whose stored leaf was itself a template did not re-render strictly, and
the conditional evaluator's `is defined`/type-test/matching handlers matched
nested tests before the outer one.
