# #2928 - literal operands of is-tests are looked up as variable names

- Issue: https://github.com/weirdbricks/krikri/issues/2928
- Modules: `ansible.builtin.debug`
- Class: behaviour (tier 1: task runs vs skips)

**What diverged.** `when: "'a' is string"` ran the task on ansible-core
(`ok: [testhost]`) but krikri skipped it. The same failure covered the whole
matrix of literal operands: `'a' is not string`, `'a' is defined`,
`1 is defined`, `1 is number`, `1.5 is float`, `'a' is iterable`,
`none is none` and `true is boolean`, all of which real evaluates true.

**Why.** The hand-rolled `is defined` and type-test handlers stripped the
` is <test>` suffix and resolved the remaining text through the variable
lookup, so a literal like `'a'`, `1` or `none` was looked up as a variable
NAME that exists nowhere and answered false. Literal operands (and
expression-shaped operands) now fall through to the engine delegation, which
evaluates the literal and hands its real value to the test.
