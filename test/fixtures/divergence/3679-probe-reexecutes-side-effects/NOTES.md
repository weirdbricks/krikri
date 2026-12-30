# 3679 - strict-undefined probe re-executes side-effecting lookups

- Issue: https://github.com/weirdbricks/krikri/issues/3679

## What diverged

`Krikri.strict_undefined_probe_failure` was called unconditionally in the
comparison fallback (`expression_evaluator.cr:1067`) and the mult/div
fallback (`:1900`), unlike the guarded call in the filter-chain rescue which
checks `probe_has_side_effecting_call?`. The probe renders the expression
again, so a side-effecting lookup such as `lookup('pipe', ...)` in an
expression that falls back was executed more times than under real
ansible-core, which templates the expression once.

## What this case pins

The failing task's transcript, matching real ansible-core 2.21.6: the
mismatched `str + list` fails with
`Error rendering template: can only concatenate str (not "list") to str`.

## Fix

Both fallback probes now skip expressions that carry a side-effecting
lookup/query via `Krikri.probe_has_side_effecting_call?`.
