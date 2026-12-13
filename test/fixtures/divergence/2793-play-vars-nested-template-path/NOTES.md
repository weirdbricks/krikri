# #2793 - play vars: a dotted path into a nested templated value sees the unrendered string

- Issue: https://github.com/weirdbricks/krikri/issues/2793

**What diverged.** A play-level `vars:` mapping whose nested VALUE is itself
`{{ }}` text (`cfg2.mm: "{{ c.mm }}"`) was walked by the hand-rolled
dotted/subscript evaluator without rendering that value first, so the next
step indexed into the raw string. `{{ cfg2.mm.large.provider }}` failed
`object of type 'str' has no attribute 'large'`, and the pure-subscript form
failed the same way, while mixed/parenthesised/filtered forms (which reach the
krikri-jinja engine, whose `JinjaVarResolver` re-renders recursively) worked.
ansible-core 2.21.6 templates each accessed value, so every form resolves.

**Fixture.** One play exercising the failing dotted and pure-subscript forms
plus the succeeding controls (`type_debug`, `keys()`, mixed access,
parenthesised base), nesting two levels deep, templates that render to a list
and to a string (path into an index), a filter on the nested template, a
template-inside-a-template, and the same shape in a `when:` and a `loop:`.
`expected.out` is real ansible-core 2.21.6.
