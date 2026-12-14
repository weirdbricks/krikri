# #2754 - `random_choice` flattened a list term instead of choosing it

- Issue: https://github.com/weirdbricks/krikri/issues/2754
- Class: behaviour (the wrong result shape for a list term)

**What diverged.** `random_choice.py` returns `[secrets.choice(terms)]`:
one whole TERM out of the term list. A list term is therefore a single
choice, and `query('random_choice', ['one', 'two'])` is
`[['one', 'two']]`. krikri flattened every term into one pool and sampled
an element, so the same call returned `['one']` or `['two']`.

**Why.** Both arms flat-mapped the terms and sampled the combined
element list (the engine arm through `terms.flat_map`/`items.sample`,
the hand-rolled one through `lookup_array`/`items.sample`). The fix
samples one term and returns it as the one-element result sequence, so a
scalar choice stays plain text while a list choice keeps Python repr
form; an empty term list returns the empty sequence real renders as
`[]`.

**Fixture.** A list variable and a list literal as task arguments, plus
the template rendering (engine path). `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6.
