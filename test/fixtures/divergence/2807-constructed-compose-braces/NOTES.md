# #2807 - constructed expressions wrapped in {{ }} were evaluated, not rejected

- Issue: https://github.com/weirdbricks/krikri/issues/2807
- Class: inventory plugin (`constructed` option handling)

**What diverged.** Real's `Constructable` evaluates a `compose` value and a
`keyed_groups[].key` through `_compose`, which calls
`Templar.evaluate_expression` on the raw text. Those are bare Jinja
EXPRESSIONS, so a value wrapped in `{{ }}` is a Jinja syntax error there,
never a template to render; `strict: false` drops that var/group and
`strict: true` fails the source. krikri handed the same text to its own
evaluator, so `compose: {made: "{{ inventory_hostname }}"}` set `made` (the
literal `{}` for this repro) and `keyed_groups: [{key: "{{ inventory_hostname }}"}]`
created a group named `k___` where ansible-core 2.21.6 creates nothing.

`groups:` conditions were already the odd one out: they go through
`evaluate_conditional`, which `ConditionalEvaluator` already models for
`when:` (whole-template conditionals are rendered then trust-checked,
delimiters elsewhere are an expression syntax error), so the host was not
added on either engine. The constructed path now routes them through the same
pre-checks so `strict: true` reports real's own wording for the empty,
multi-span and mixed-delimiter shapes instead of the generic "Error while
evaluating conditional" wrapper (the whole-value shape's strict wording is a
known gap, below).

**Real's behaviour, live-verified vs ansible-core 2.21.6.** At both default
verbosity and `-vvv`, a `strict: false` source prints NOTHING for any of these;
the entry is simply skipped:

| option | value | real (strict: false) | real (strict: true) |
| --- | --- | --- | --- |
| `compose` | `"{{ inventory_hostname }}"` | var not set | `Could not set made for host app1: Syntax error in expression. Template delimiters are not supported in expressions: expected token ':', got '}'` |
| `keyed_groups[].key` | `"{{ inventory_hostname }}"` | no group | `Could not generate group for host app1 from {{ inventory_hostname }} entry: Syntax error in expression. Template delimiters are not supported in expressions: expected token ':', got '}'` |
| `groups` | `"{{ inventory_hostname }}"` (delimiters span the whole value) | no group | `Could not add host app1 to group braced: Encountered untrusted template or expression.` |
| `groups` | `"{{ inventory_hostname }} == 'app1'"` (mixes braces and a bare condition) | no group | `Could not add host app1 to group mixed: Syntax error in expression. Template delimiters are not supported in expressions: expected token ':', got '}'` |
| `groups` | `""` | no group | `Could not add host app1 to group g1: Empty conditional expressions are not allowed.` |
| `groups` | `"platform == 'linux'"` (bare control) | group added | group added |

The two `groups` shapes take different evaluator paths: delimiters that start
AND end the value are rendered first and the rendered string is then refused
as an untrusted expression, while delimiters anywhere else never get rendered
at all (the raw text is compiled as a Jinja expression). A `{% %}`/`{# #}`
delimiter is the same syntax-error sentence with a position/content-dependent
parse tail, which this engine does not model.

**Fix.** `ConditionalEvaluator.expression_template_delimiter_error` composes
the exact message for the `{{ }}` shapes (same Jinja parse tail as the
existing `template_delimiter_error`, but WITHOUT its all-template exclusion,
which belongs to conditionals only). `apply_compose`, `keyed_group_key` and
`constructed_group_condition` in `src/krikri/inventory_plugins.cr` reject
those values before any template evaluation.

**Fixture.** `inventory.ini/` is the directory inventory (`00-hosts.ini` then
`01-constructed.yml`): a compose wrapped in delimiters, a whole-template group
condition, a group condition mixing braces with a bare condition, a bare
control condition, and a keyed_groups key wrapped in delimiters. The playbook
prints `made` and `group_names`; real shows the var as undefined and only
`app`/`bare` as groups. `env.txt` pins `PYTHONWARNINGS=ignore` for this box's
capture-machine cryptography warning (same as 2738).

**Not pinned here: `strict: true`.** Real fails only the constructed FILE and
prints one warning per attempted plugin, while krikri reports one failure per
`-i` source, so a strict-failure transcript cannot be pinned in this corpus
(same limit 2723 records). The unit specs in
`test/unit/inventory_plugins_test.cr` assert the strict messages instead.

**Known gaps, unchanged by this fix.** A whole-template `groups:` condition is
still handed to `ConditionalEvaluator` as-is, so a rendered STRING is never
re-evaluated as an expression the way real's trusted indirection allows:
`groups: {g: "{{ expr }}"}` with `expr` holding another expression string adds
the group on real ansible-core but not on krikri. For an UNTRUSTED rendered
value (`"{{ inventory_hostname }}"`, the fixture's `braced` entry) the outcome
matches (no group at `strict: false`, source fails at `strict: true`) but the
strict: true wording is `'app1' is undefined` instead of "Encountered untrusted
template or expression.". Both are the pre-existing trust-tagging gap the
`when:` evaluator has for the same shape, not something this inventory fix
introduced. `{% %}`/`{# #}` delimiter messages also lack real's
position-dependent parse tail (the same limit `template_delimiter_error`
documents).
