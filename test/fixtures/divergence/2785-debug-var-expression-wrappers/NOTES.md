# #2785 - debug `var:` expression failures leak Jinja's `line N:` wording

- Issue: https://github.com/weirdbricks/krikri/issues/2785

**What diverged.** ansible's debug action evaluates `var:` as a Jinja
expression (`evaluate_expression`) and wraps every failure of it in
`Error while resolving \`var\` expression.`, with the engine adding
`Error rendering expression:` for a runtime failure or `Syntax error in
expression:` for a compile failure. krikri reused the engine's raw text,
which carries a `line N:` prefix and no wrapper, so the [ERROR] header,
the `<<< caused by >>>` segment and the fatal msg JSON all differed.

**Fixture.** The three shapes the issue lists, in the flow-mapping task
form the repro used: a division by zero (`Error rendering expression:`),
a missing lookup file (whose "The lookup plugin 'file' failed: ..." text
real does NOT re-wrap), and `[1,2]x` (Jinja's `chunk after expression`).
`ignore_errors: true` lets all three run. `expected.out` is real
ansible-core 2.21.6.
