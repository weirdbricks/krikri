# #3592 - `when:` with joined string literals, a chained comparison or a leading minus

- Issue: https://github.com/weirdbricks/krikri/issues/3592
- Task: a `when:` comparison using `~` between literals, a chained comparison,
  or a unary minus operand
- Class: tier 1 behaviour (silently wrong verdict or wrong failure instead of
  the expression's value)

**What diverged.** The conditional evaluator split the text on operators, so
`'a' ~ 'b'` looked like one quoted literal, `1 < n < 3` split at the first `<`,
and `-n` was looked up as a variable name. An expression that uses such syntax
now goes whole to the kri-kri-jinja engine, which parses the operators with
real's precedence and chaining.
