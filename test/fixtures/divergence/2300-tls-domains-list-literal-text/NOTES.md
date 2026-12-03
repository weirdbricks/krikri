# #2300 - a set_fact built from a block tag plus literal text kept the list chunk's type (ansible: str)

- Issue: https://github.com/weirdbricks/krikri/issues/2300
- Repro: sorrowless.tls's `tasks/clear_old_configs.yml` tasks (role vars inlined, no role needed), `-i inventory.ini`
- Diverged on krikri 0.9.3439 vs ansible-core 2.21.6

**What diverged.** The role builds a fact from a folded `>` scalar whose
body mixes output nodes with literal text:

```yaml
list_delete_subdirectories: >
  {{ list_delete_subdirectories | default([]) }} +
  {% if ... %}...{% else %}
  []
  {% endif %}
```

With `acme_domains: []` that renders one list output node (`[]`) plus the
literal ` + ` and ` ` nodes. Real ansible stores the STR `"[] +  [] \n"`
(its own `debug` prints it, and the following `with_items:` file loop runs
once with that string as the item, reporting `ok`); krikri dropped
everything but the chunk and stored the empty LIST, so the debug printed
`[]` and the `with_items:` loop skipped - the task result and the PLAY
RECAP counters diverged with it.

**Why.** For a `{%`-bearing set_fact value, krikri native-types the render
by its output chunks (issue #1686): one non-stringified `{{ }}` chunk keeps
its type. It only counted `{{ }}` chunks, so literal text nodes beside
that chunk went unnoticed. ansible's native_concat keeps a chunk's type
only for a genuinely ONE-node render - one literal text node joins the
nodes into a plain str, whatever the chunk's type (live-verified vs 2.21.6:
`{{ [] }} + {% if x %}[]{% endif %}` and `{% if true %}x{% endif %}{{ []
}}` are both str, while `{% if false %}x{% endif %}{{ [] }}` and a
folded scalar ending in `{% endif %}\n` are still the list).

**Fix.** JinjaRenderer records the text each captured chunk renders to and
the render's own node output (before its trailing-newline repair);
`#sole_output_chunk?` then tells a one-node render from one that emitted
literal text too, and a block-tag value with literal text keeps the plain
rendered string instead of the chunk's native type.

**Fixture.** `playbook.yml` is the role's three tasks verbatim (vars
inlined); `file: state=absent` on the odd path is a no-op, nothing mutates
the host.
