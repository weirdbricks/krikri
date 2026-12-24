# 3293 - pipe lookup re-evaluated for empty and "[]" param renders

- Issue: https://github.com/weirdbricks/krikri/issues/3293

## What diverged

In `TaskExecutor#substitute_task_params`, two byte-identical probe
blocks re-evaluated a whole-span expression after the normal
substitution had already run it: when the rendered value was empty
(the None-vs-"" probe) and when it was the text `[]` (the string-vs-
list probe). Both called
`ExpressionEvaluator#evaluate_structured(whole_span_expression(...))`
with no `probe_has_side_effecting_call?` guard, unlike the
`whole_span_native_param_wire` path above them. A
`lookup('pipe', ...)` param was therefore executed twice per task
(and twice per loop item), where real ansible-core templates a
param exactly once.

Live-verified against pinned ansible-core 2.21.6 with the playbook
here (a plain `ping: data:` param, since debug's `msg:` takes the
already-single-evaluation native-typed path): a pipe lookup that
appends one `x` per run and prints nothing leaves `x` under real
and `xx` under krikri; the `[]`-printing pipe in a two-item loop
adds two more under real and four more under krikri (totals `xxx`
vs `xxxxxx`). The final param value and type were otherwise the
same on both engines.

## What this case pins

The execution count made visible in the playbook's own output: the
counter file the pipe command appends to is read back with a
`file` lookup in a later debug task, so the transcript itself
records how many times each pipe lookup ran. The empty-render probe
(count1), the `[]`-render probe inside a loop (count2). Real's
transcript is `count1=[x]` then `count2=[xxx]`.

## Fix

Both probes now call one helper,
`whole_span_probe_structured`, which refuses to re-evaluate when
the span carries a side-effecting lookup/query or a changing
filter/global (`password_hash`, `encrypt`, `random`, `shuffle`,
`now`/`utcnow`) and returns nil otherwise, exactly like the old
probes did on failure. The param's value and type are unchanged.
