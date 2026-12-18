# #3003 (audit follow-up) - the bare-string `ignore_files:` deprecation's shape and placement

- Issue: https://github.com/weirdbricks/krikri/issues/3003 (the audit that found this)
- Class: output gap (deprecation shape + order), `include_vars` `dir:` path

## What diverged (live-verified against ansible-core 2.21.6)

Real's include_vars action files the bare-string `ignore_files:`
deprecation from `_set_dir_defaults` - after the task args rendered (so the
arg-read `INJECT_FACTS_AS_VARS` block is filed into the task's
DeferredWarningContext FIRST and the two display in that order) and after
`_set_args`'s own checks (`The 'extensions' option must be a list.` beats
it), but before `_set_root_dir`'s directory work. `display.deprecated`
receives the argument VALUE as `obj`, so the block carries the
`ignore_files:` value token's own SourceContext (Origin + excerpt + caret)
and the "Use a list of strings instead." help line.

krikri emitted a bare line (no Origin, no help line) from
`include_vars_early_failure` - at arg-validation time, ahead of the arg
render's own deprecation and ahead of the extensions check.

## Root cause

The emission sat inside the combined early-failure check (which runs before
the path render), instead of at real's `_set_dir_defaults` stage - which
only a `dir:` load ever reaches (a file: or null-source task never
deprecates at all).

## Fix

`include_vars_early_failure` is split into real's two stages (validation/
_set_args, then the source-path work); the `dir:` path renders its
argument, files the deprecation through the deprecation capture (so it
displays at the result's display point, behind the apply-point
reserved-name warnings) with the value token's Origin block and help line,
and only then runs the source-stage failures. Non-dir: shapes no longer
print it at all, like real.

## Case

A `dir:` load whose argument reads a gathered fact (the INJECT_FACTS_AS_VARS
block) with a bare-string `ignore_files:` and a loaded file carrying a
reserved top-level key (the [WARNING] block), pinning all three blocks'
order and the deprecation's exact shape. `expected.out` is
`bin/krikri-capture-case`'s capture from ansible-core 2.21.6.
