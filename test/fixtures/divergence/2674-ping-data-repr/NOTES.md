# #2674 - ping's `data:` str()-converts a whole-span template's value

- Issue: https://github.com/weirdbricks/krikri/issues/2674
- Class: executor param finalization (check_type_str options)

`ping:`'s `data:` is a `type: str` option, and ansible-core's own
`check_type_str` converts a non-string value with `to_native()` - Python's
`str()` - so a natively-typed list/dict arrives at the module as its Python
repr.

**Verified against real ansible-playbook 2.21.6** (captured with
`bin/krikri-capture-case`, never from krikri): a whole-span `{{ }}` template
keeps the expression's type, so

- `data: "{{ [42] }}"` returns `"[42]"`
- `data: "{{ {'k': 'v'} }}"` returns `"{'k': 'v'}"`

and the literal forms (`data: [a, b]` -> `"['a', 'b']"`,
`data: {k: v, n: 2}` -> `"{'k': 'v', 'n': 2}"`) keep agreeing.

Before the fix krikri rendered the templated container to its JSON-compact
wire text instead (`"[42]"` happened to match, `['a', 'b']` did not:
`data: "{{ ['a', 'b'] }}"` returned `["a","b"]`).
