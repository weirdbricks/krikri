# 3704 - expression_evaluator side_effecting_call? duplicated and weakened the shared guard

- Issue: https://github.com/weirdbricks/krikri/issues/3704

## What diverged

`ExpressionEvaluator#side_effecting_call?` was a private duplicate of
`Krikri.probe_has_side_effecting_call?`. Its substring checks matched
non-call text like a literal `'lookup('` in a container, so structured
container output skipped Python-repr formatting (`val=["lookup("]` instead
of `val=['lookup(']`), and its narrower checks missed custom filter plugins,
so formatting container-shaped output re-rendered the expression and ran a
side-effecting `filter_plugins` filter twice.

## What this case pins

The combined transcript matching real ansible-core 2.21.6: the literal text
renders as Python repr and the custom filter runs once (`count=1`).

## Fix

The shared guard now matches lookup/query/q call syntax only outside quoted
text (allowing whitespace before the paren), and the expression evaluator
delegates to it with its vars so custom filter plugins are covered too.
