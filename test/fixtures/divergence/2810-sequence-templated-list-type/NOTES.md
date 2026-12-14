# #2810 - a templated list term names a tagged number where real names int

- Issue: https://github.com/weirdbricks/krikri/issues/2810
- Residual from #2804 (the `with_sequence:` spec parser it introduced)

**What diverged.** `with_sequence:` is the sequence lookup plugin invoked
through a query(), and a source that is not TEXT fails the task with the
plugin's own TypeError:

```
unknown error parsing with_sequence arguments: <term>. Error was:
expected string or bytes-like object, got '<type>'
```

The `<type>` is the value's Python class. #2804 fixed that message for a
YAML-sourced value, but treated every number as the datatag wrapper the YAML
loader puts on a scalar (`_AnsibleTaggedInt`/`_AnsibleTaggedFloat`). A
number the template expression itself wrote never passed through the YAML
loader, so real names the plain Python type instead
(live-verified vs 2.21.6):

| source | real's type name |
| --- | --- |
| `with_sequence: "{{ [1, 2] }}"` | `int` (the issue's repro) |
| `with_sequence: "{{ [1.5] }}"` | `float` |
| `with_sequence: "{{ yaml_ints }}"`, `yaml_ints: [1, 2]` | `_AnsibleTaggedInt` |
| `with_sequence: "{{ [yaml_ints[1], 2] }}"` | `_AnsibleTaggedInt` (element read from YAML) |
| `with_sequence: "{{ 5 }}"` | `_AnsibleTaggedInt` (a templated scalar is finalized/tagged) |
| `with_sequence: 7` (unquoted YAML int) | `_AnsibleTaggedInt` |
| `with_sequence: [3, 4]` | `_AnsibleTaggedInt` |
| `with_sequence: {a: 1}` | `_AnsibleLazyTemplateDict` |
| `with_sequence: true` | `bool` |
| `with_sequence: null` | no type name: the source is refused while the playbook loads ("you must specify a value when using with_sequence"), so it is not in this case |

A list source element that resolves to a list stays ONE list term and is
refused as `_AnsibleLazyTemplateList`; a templated list of strings
(`{{ ['1-3'] }}`) is accepted and generates the range, so the distinction
only matters for non-text elements.

**Fix.** `LoopResolver.sequence_term_type_name` takes a `plain_number` flag
for the int/float arms, and the executor's deferred-sequence resolution
consults the expression's own top-level list literal: an element written as
a numeric token there is plain, while anything read from a variable keeps
the tagged default. Containers stay the lazy types, and bool/None are never
tagged.

**Case.** Every shape from the table above that is not a parse-time error,
plus the working controls (a templated list of strings, an unquoted YAML int
that must stay tagged as #2804 pinned it). All failing tasks carry
`ignore_errors: true` so the whole transcript is recorded, and the play ends
with the refused list-source element. `expected.out` is real ansible-core
2.21.6, captured with
`bin/krikri-capture-case test/fixtures/divergence/2810-sequence-templated-list-type`.
