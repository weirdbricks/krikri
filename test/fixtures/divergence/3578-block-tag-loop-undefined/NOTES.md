# #3578 - undefined variable in a block-tag loop source

- Issue: https://github.com/weirdbricks/krikri/issues/3578
- Task: a `loop:`/`with_items:` source written as `{% if %}...{% endif %}`
- Class: tier 1 (structured failure output + loop typing)

**What diverged.** A block-tag loop source was handed to the hand-rolled
expression evaluator, where `{% ... %}` both got mistaken for a bare scalar
(no `{{`) and, because it starts with `{` and ends with `}`, was parsed as a
dict literal - so an undefined name came back as `{}` and failed with "The
`loop` value must resolve to a 'list', not 'dict'." instead of real's
`Task failed: 'nope' is undefined`. The block-tag render was also lenient:
a false branch's undefined and a single output chunk's native type (list,
string, dict, or None for an empty render) were lost. Direct and
stored-variable block-tag sources now render strictly with chunk-typed
values. A stored variable whose own template bottoms out at a missing name
now fails the task even when only stored in a list (`[ok, bad]`) or reached
through another block-tag variable, a filter failure inside the block tag
keeps real's bare filter-plugin failure, a malformed tag reports the
compile-time syntax error before any undefined-name scan, and with_items/
with_dict block-tag scalars take the same template path (with_dict's own
remaining lookup wording differences are tracked separately).
