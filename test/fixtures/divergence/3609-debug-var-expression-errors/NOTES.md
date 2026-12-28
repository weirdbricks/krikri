# #3609 - debug `var:` expression path drops filter-plugin wrappers, escape decoding and cause chains

- Issue: https://github.com/weirdbricks/krikri/issues/3609
- Task: `debug: var:` evaluating a Jinja expression whose filter fails, as
  opposed to `debug: msg:`
- Class: tier 1 behaviour (a failed task succeeded, or its error wording and
  cause chain differed from ansible)

**What diverged.** ansible-core's debug action evaluates `var:` through
`evaluate_expression(raw_var_arg)`, which uses vanilla Jinja string-literal
decoding; krikri evaluated the same text with the inline task-param lexer's
verbatim strings, so `'abc' | regex_replace('b', '\\\\q')` kept `\\q` and
succeeded instead of failing `bad escape \q at position 0`. A filter that
raised on this route also bypassed the task-argument error translation: `log`,
`pow`, `commonpath` and `indent` reported bare engine text under
`Error rendering expression:` instead of `The filter plugin
'ansible.builtin.<name>' failed: ...`, and chained plugin causes (hash's
hashlib ValueError, strftime's rejected epoch, reverse's iterable check,
json_query's UnknownFunctionError) had no extra Origin-less cause stanza.
`msg:` and the other paths already matched these shapes.

**Fixture.** One task per failing filter shape on `var:` (the issue's
regex_replace case plus unknown group/pattern, log, pow, indent, split,
commonpath, hash, strftime, reverse, json_query), `msg:` counterparts for the
issue's two cited examples, and guards that an unknown filter still reports
the expression syntax error and an undefined value still becomes the inline
marker. `expected.out` is real ansible-core 2.21.6.
