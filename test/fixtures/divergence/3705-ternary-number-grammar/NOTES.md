# #3705 - expression_evaluator: stale ternary, number-grammar, and spliced comment blocks

- Issue: https://github.com/weirdbricks/krikri/issues/3705
- Class: audit of code comments (no behavior divergence)

## What diverged

None at runtime: this is a comment-only fix. The stale documentation claimed
ternary splitting used the last top-level ` else `, that the Jinja lexer
rejected `1e10`/`1_000`/`0x1F`, and carried spliced comment fragments. The
case pins the actual behavior real ansible-core 2.21.6 exhibits and krikri
matches: right-associative chained ternary, exponent/underscore/radix numeric
literals, and Bool-as-int arithmetic.

## Fix

Corrected the comments in `src/krikri/variable_substitutor/expression_evaluator.cr`
and added unit coverage in `test/unit/expression_evaluator_test.cr`.

## Case

`expected.out` is `bin/krikri-capture-case`'s capture from ansible-core 2.21.6.
