# 3605 - default()'s boolean= keyword argument is misparsed and loses its cause chain

- Issue: https://github.com/weirdbricks/krikri/issues/3605
- Class: tier 1 behaviour (an invalid `boolean=` argument must fail the task
  with real's type name and separate `<unknown>` cause record)

**What diverged.** The hand-rolled `FilterEngine` behind list-valued task
arguments and `when:` clauses read `default()`'s second argument as raw text,
so `default('D', boolean=1)` resolved the literal `boolean=1` as an undefined
name and reported `not 'NoneType'` instead of `not 'int'`. With no offending
value to record, the failure also folded the detail into the wrapper line
instead of emitting ansible's extra `<<< caused by >>>` record holding the
value. The keyword form is now parsed into `default_value`/`boolean` slots
(stripping the keyword name, resolving the expression and validating its
Python type like the positional form), in any keyword order, and the `value=`
binding error reports Python's "multiple values" wording.

**Fixture.** Localhost debug tasks with list-valued `msg` (structured
hand-rolled evaluator path) and a `when:` clause: `boolean=1`, `boolean='x'`,
`boolean=none`, `boolean='true'`, positional `1`, valid `boolean=true`/`false`,
keyword order, `default_value=` with `boolean=`, and the `value=` binding
error.
