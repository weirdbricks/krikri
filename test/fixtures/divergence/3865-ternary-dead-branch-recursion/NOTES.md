# 3865 - ternary dead branch referencing a recursively-templated var

- Issue: https://github.com/weirdbricks/krikri/issues/3865
- Class: eager dead-branch evaluation (split from #3719)

## What diverged

With `a: "{{ b }}"` / `b: "{{ a }}"`, a ternary whose DEAD branch names `a`
(`{{ a if false else 'safe' }}`) renders `safe` on ansible-core 2.21.6: the
frame-open name read resolves `a` to a lazy value and never forces the cycle.
krikri's `emit_frame_open_read` speculatively resolved the string-valued name
and propagated the recursion guard's failure, failing standalone, embedded-span
and `when:` forms with "Recursive loop detected in template".

The standalone and embedded-span forms both route through
`emit_expression_fact_deprecations`; the `when:` form through
`emit_condition_fact_deprecations`. Both call `emit_frame_open_read`.
