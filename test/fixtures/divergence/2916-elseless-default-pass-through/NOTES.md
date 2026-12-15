# #2916 - a false else-less conditional is not coalesced by `default`

- Issue: https://github.com/weirdbricks/krikri/issues/2916
- Class: behaviour (tier 1: a wrong rendered value, and a task that runs where
  real fails) plus structured output (the filter-plugin failure wording)

**What diverged.** In real, an else-less inline conditional whose condition is
false is Jinja2's BASE `Undefined` carrying the no-else hint
(`jinja2/compiler.py`'s `cond_expr_undefined` call): any consumer that
converts it raises

    the inline if-expression on line 1 evaluated to false and no else section was defined.

and ansible treats it differently from the marker an unresolved name yields:
`| default('D')` does NOT replace it (so `pre{{ ("A" if false) | default("D")
}}post` renders `prepost`, not `preDpost`), while `| int` fails the task with

    The filter plugin 'ansible.builtin.int' failed: the inline if-expression on
    line 1 evaluated to false and no else section was defined.

krikri bound a hintless base Undefined, coalesced it in `default`, and let the
hand-rolled chain answer the `int` case with 0.

**Why.** `default`/`d` on krikri's shared engine now follow ansible's
`ansible_default` (only the classic undefined marker is coalesced;
`CondExprUndefined` - the no-else value - passes through), the engine's value
renders as "" at a text boundary, and a converting filter that consumes it is
reported as that filter plugin's own failure. The engine half (the hint and the
`CondExprUndefined` type) is the krikri-jinja shard's.
