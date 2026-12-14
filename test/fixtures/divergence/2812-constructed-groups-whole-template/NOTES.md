# #2812 - constructed: a groups: clause that is one whole template is not re-evaluated

- Issue: https://github.com/weirdbricks/krikri/issues/2812
- Class: inventory plugin (`constructed` option semantics)

**What diverged.** A `groups:` clause that is one whole `{{ }}` template was
not evaluated the way `ansible-core` 2.21.6 evaluates it. Real's
`Templar.evaluate_conditional` templates the whole span first
(`_normalize_and_evaluate_conditional`): a **non-string** result IS the
clause's value (real deprecates the delimiters and then requires a bool),
while a **string** result is re-evaluated as an expression (the documented
`{{ cexpr }}` indirection). krikri passed the raw delimited text to its
`ConditionalEvaluator`, which does not parse `{{ ... }}` as a whole-template
conditional, so every such clause fell through to the truthy non-empty string
fallback: `made: "{{ enabled | default(false) }}"` added the group even with
`enabled` unset (real renders the bool `False`, prints the
conditional-as-template deprecation and adds no group), and a clause rendering
to the string `"1 == 2"` or to the int `1` added it too.

**Root cause.** `InventoryPlugins.apply_constructed_groups` called
`ConditionalEvaluator.evaluate` on the raw clause and had no all-template arm,
and nothing emitted real's delimiters deprecation at inventory-parse time.

**Fix.** `ConditionalEvaluator.evaluate_all_template` now implements real's
all-template arm (render the span, re-evaluate a string result, treat a native
result as the verdict under real's bool rule), and the constructed `groups:`
path uses it, emitting the delimiters deprecation for a non-string render
Origin'd at the clause's own YAML value token (`source_map`'s
`groups/<name>` path, which matches real's `file:line:column` and excerpt).

**This case.** `inventory.ini/` is the directory inventory from the issue's
repro: `00-hosts.ini` plus four constructed sources, one per render shape.
`01-constructed-default.yml` is the issue's clause verbatim with `enabled`
unset (bool `False` render: deprecation block, no group).
`02-constructed-string-truthy.yml` renders the string `"1 == 1"` (re-evaluated
true: group added, no warning). `03-constructed-string-falsy.yml` renders
`"1 == 2"` (re-evaluated false: no group, no warning).
`04-constructed-number.yml` renders the int `1` (non-bool native value: its own
deprecation block, no group). The playbook prints `group_names`, so the
transcript pins both memberships and warnings.

**Not pinned.** Under `strict: true` the same decision is now taken, but a
failing clause fails the whole source and real then prints its full
inventory-plugin failure block (`Failed to parse inventory with 'auto'
plugin`, the `caused by` chain, then the auto/yaml/ini fallbacks) and keeps
going with rc=0, which is a separate, unpinned divergence in krikri's
inventory-source failure reporting. Real 2.21.6 also raises
`Conditional expressions must be strings.` for a `groups:` value that is a
LIST, where krikri still evaluates the list's string items; likewise not part
of this issue. Captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`; `env.txt` silences this capture machine's own
cryptography deprecation warning, which krikri cannot emit (see the corpus
README).
