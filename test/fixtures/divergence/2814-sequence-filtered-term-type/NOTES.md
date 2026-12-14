# #2814 - a filtered templated term still names the tagged YAML number

- Issue: https://github.com/weirdbricks/krikri/issues/2814
- Residual from #2810 (which classified a bare list literal's elements)

**What diverged.** `with_sequence:` is the sequence lookup plugin invoked
through a query(), and a term that is not TEXT fails the task with the
plugin's own TypeError:

```
unknown error parsing with_sequence arguments: <term>. Error was:
expected string or bytes-like object, got '<type>'
```

`<type>` is the runtime class of the element. #2810 named a bare Jinja list
literal's numbers as plain `int`/`float`, but only when the whole term was
that literal: source-text inspection did not look past a filter chain, so
`with_sequence: "{{ [1, 2] | list }}"` (the issue's repro) still reported
`_AnsibleTaggedInt` where real reports `int`.

Real's rule is provenance, not the filter itself (live-verified vs 2.21.6):
a number the YAML loader read keeps its datatag through every filter that
merely passes the value along, and is a plain Python number when the
expression built it.

| term source | real's type name |
| --- | --- |
| `{{ [1, 2] \| list }}` | `int` (the issue's repro) |
| `{{ [1, 2, 2] \| unique }}` | `int` |
| `{{ [6, 5] \| sort }}` | `int` |
| `{{ [13, 14] \| reject('equalto', 14) }}` | `int` |
| `{{ [17, 18] \| reverse \| list }}` | `int` |
| `{{ [[19], [20]] \| flatten }}` | `int` |
| `{{ [21] + [22] }}` | `int` |
| `{{ ([41, 42]) \| list }}` | `int` |
| `{{ (43, 44) \| list }}` | `int` (a parenthesized tuple) |
| `{{ range(23, 25) \| list }}` | `int` |
| `{{ [15, 16] \| map('int') }}` | `int` (map rebuilds the numbers) |
| `{{ [25, 26] \| to_json \| from_json \| list }}` | `int` (rebuilds them) |
| `{{ yaml_ints \| list }}`, `yaml_ints: [1, 2]` | `_AnsibleTaggedInt` |
| `{{ yaml_dup \| unique }}`, `yaml_dup: [3, 3, 4]` | `_AnsibleTaggedInt` |
| `{{ yaml_desc \| sort }}`, `yaml_desc: [5, 4]` | `_AnsibleTaggedInt` |
| `{{ yaml_reject \| reject('equalto', 8) }}` | `_AnsibleTaggedInt` |
| `{{ yaml_nested \| flatten }}`, `yaml_nested: [[11], [12]]` | `_AnsibleTaggedInt` |
| `{{ yaml_map \| map('int') }}`, `yaml_map: [9, 10]` | `int` |
| `{{ yaml_floats \| sort }}`, `yaml_floats: [1.5, 2.5]` | `_AnsibleTaggedFloat` |
| `{{ [2.5, 1.5] \| sort }}` | `float` |
| `{{ [27, 28] \| map('float') \| list }}` | `float` |
| `{{ [29, 30] \| map('string') \| list }}` | no error: strings are text terms |
| `{{ ['31-33'] \| list }}` | no error: generates 31..33 |

The #2810 controls are kept (bare literal list, a mixed literal/YAML list,
and a templated scalar that finalization tags), so the case also proves the
new classification did not widen past list elements.

**Fix.** The deferred sequence resolution now splits a whole `{{ }}` term
into its base and filter chain and classifies each element by where it came
from: a value-rebuilding filter (`map`, `to_json`/`from_json`, `int`,
`float`, `bool`, `round`) or a `range()` base emits plain numbers, a
literal list (`[1] + [2]`, a parenthesized `([1, 2])` or tuple `(1, 2)`,
and `| flatten` splicing a nested literal) is checked per element, and
everything else keeps the tagged default.

`expected.out` is real ansible-core 2.21.6, captured with
`bin/krikri-capture-case test/fixtures/divergence/2814-sequence-filtered-term-type`.
