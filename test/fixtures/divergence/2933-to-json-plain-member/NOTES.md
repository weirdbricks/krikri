# #2933 - to_json rendered a container member that was already plain text

- Issue: https://github.com/weirdbricks/krikri/issues/2933
- Class: structured output (rendered result value)

**What diverged.** `{{ {'b': '{{ quote_var }}'} | to_json }}` and
`{{ ['{{ quote_var }}'] | to_json }}` printed `say hi` where real
ansible-core 2.21.6 serializes the plain string member verbatim as
`{{ quote_var }}`. The same double render hit a variable whose member is
a single template render producing template text.

**Why.** The serializer's whole-container guard re-ran
`rerender_nested_templates` over every leaf containing `{{`, so it could
not tell a deferred lazy-variable member from an ordinary string already
produced by the expression. Real renders a lazy member once and never
re-templates that result (`_jinja_bits.py:1028` `_finalize_dict`); only a leaf
the container walk actually deferred (an undefined member) must still
fail on serializer access, so the guard now raises only for those
recorded deferred leaves and leaves finished text untouched.
