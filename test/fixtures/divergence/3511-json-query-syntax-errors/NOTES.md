# 3511 - community.general.json_query: jmespath.py syntax errors and unknown-function cause

- Issue: https://github.com/weirdbricks/krikri/issues/3511
- Class: output gap (lexer/parser error wording, an exception-chain stanza,
  plus two parser acceptance gaps)

## What diverged

krikri raised its own `Invalid jmespath expression: expected ... in "..."`
messages for syntax errors, dropped the extra `<<< caused by >>>` stanza
real prints for an unknown function, accepted a bare number as a JSON
literal, and rejected valid slices whose step or bounds were omitted
(`foo[1:2:]`, `foo[::]`).

## What real does

community.general's `json_query` runs jmespath 1.0.1 and prints its error
text verbatim under `JMESPathError in json_query filter plugin:`:

- a `LexerError` prints `Bad jmespath expression: <message>:\n<expression>\n`
  with a caret at the 0-based lexer position;
- a `ParseError` prints
  `<reason>: Parse error at column N, token "<value>" (<TYPE>), for
  expression:\n"<expression>"\n` with a caret at column N+1 (1-based for the
  quoted expression);
- a dot right-hand side at EOF is a `ParseError` (`Expecting: [...], got:
  eof`), not an `IncompleteExpressionError`; a bare number is `invalid
  token`;
- slices allow omitted bounds and step: `foo[1:2:]`, `foo[::]`, `foo[::2]`;
- `UnknownFunctionError` is raised from jmespath.py's `except KeyError`
  block, so Ansible's exception chain prints one more Origin-less
  `<<< caused by >>>` stanza repeating `Unknown function: foo()` after the
  filter wrapper's own stanza.

## Coverage

Every task is a failure that `ignore_errors` keeps going past (plus the
completing value-edge siblings in `3511-json-query-value-edges`).
`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
