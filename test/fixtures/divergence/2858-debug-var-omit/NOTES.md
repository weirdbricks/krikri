# #2858 - `debug: var=omit` prints real's `<<Omit>>` placeholder

- Issue: https://github.com/weirdbricks/krikri/issues/2858
- Diverged on krikri 0.9.3857 vs ansible-core 2.21.6

**What diverged.** `debug: var=omit` printed krikri's internal sentinel
(`"omit": "__crystal_ansible_omit__"`) where real prints
`"omit": "<<Omit>>"`.

**Why.** `var:` is evaluated as a Jinja EXPRESSION by real debug's action
(`evaluate_expression(raw_var_arg)`), so an expression that finalizes to the
`omit` singleton raises `AnsibleValueOmittedError`, which debug catches and
reports as Python's repr of `Omit`, `<<Omit>>`, warning that a placeholder
was used instead. krikri resolves the name through the variable model, where
`omit` is the internal sentinel used to drop a parameter, and printed that
sentinel as the value.

**Fix.** The debug action plugin and the async/manual debug binary map a
whole value equal to the omit sentinel to `<<Omit>>`. The action plugin also
carries the `var:` argument's own value token as the warning's Origin, and
the display emits real's placeholder warning there (deduped like every
`Display.warning`).

**Fixture.** The issue's repro plus the same expression in mapping form, so
both source shapes of the warning's Origin are pinned.
