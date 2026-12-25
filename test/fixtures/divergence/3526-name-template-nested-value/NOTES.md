# 3526 - a name referencing a variable whose own value fails

- Issue: https://github.com/weirdbricks/krikri/issues/3526
- Class: output text - warning/banner differ from real ansible

## What real does (ansible-core 2.21.6)

The referenced value compiles/renders as its own template: a compile failure in it replaces just that span with one "Syntax error in template:" marker (name literals survive); a runtime filter failure splices its plugin-failure marker inline with no truncation; a syntax error in the value names the offending token.

## What krikri did

Some shapes bannered the raw `{{ var }}` text with no warning at all (the lenient substitute handed the unrendered template back), and a compile-failing value replaced the whole name instead of just the span.

## Fixture

`expected.out` is `bin/krikri-capture-case`'s capture from real ansible-core 2.21.6 (PYTHONWARNINGS=ignore).
