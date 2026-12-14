# #2830 - with_subelements is the lookup, so its own term error is the failure

- Issue: https://github.com/weirdbricks/krikri/issues/2830

**What diverged.** A `with_subelements:` source that does not supply the
subkey term never reached the subelements lookup in krikri: the keyword's
parser required both a list and a key, so the task was not treated as a loop
at all and ran once with `item` unbound. The transcript then showed a
task-argument finalization failure:

```
[ERROR]: Task failed: Finalization of task args for 'ansible.builtin.debug' failed: Error while resolving value for 'msg': 'item' is undefined
```

Real ansible hands the keyword's terms to the plugin regardless of how many
there are, and the plugin's own checks refuse them - a lookup-shaped failure,
whose empty message argument leaves the trailing comma:

```
[ERROR]: The lookup plugin 'subelements' failed: subelements lookup expects a list of two or three items,
Origin: <unknown>

invoke_lookup()

fatal: [localhost]: FAILED! => {"msg": "The lookup plugin 'subelements' failed: subelements lookup expects a list of two or three items,"}
```

Real's `Task._get_loop_items` builds the terms from the keyword's value: a
YAML sequence contributes one term per element, while any OTHER value is ONE
term that is first resolved as a whole template expression - and a LIST
result of that resolution IS the term list. That is why the issue's repro
changes message with the length of the list it renders (live-verified vs
2.21.6):

| source | plugin terms | real's result |
| --- | --- | --- |
| `["{{ people_with_attrs }}"]` | 1 | term-count refusal |
| `"{{ single_person \| map(attribute='name') \| list }}"` (the issue's repro, one person) | 1 | term-count refusal |
| `"{{ people_with_attrs \| map(attribute='name') \| list }}"` (two people) | 2 | `... first a dict or a list, second a string pointing to the subkey` |
| `"{{ [people_with_attrs, 'attrs'] }}"` | 2 | iterates |
| `["{{ people_with_attrs[0].name }}", attrs]` | 2, scalar first term | the same first-term type refusal |
| `[]` | 0 | term-count refusal |
| `[[], attrs]` | 2, empty parent list | `skipping:` (zero items) |
| `[[1, 2], attrs]` | 2, non-dict element | `subelements lookup expects a dictionary, got '1'` |
| `[people, attrs]` with one item missing `attrs` | 2 | `could not find 'attrs' key in iterated item '{'name': 'c'}'` |
| `[people, attrs, {skip_missing: true}]` | 3 | that item is skipped |

The last two are pinned here because krikri's own copy of the plugin logic
(`LoopResolver.with_subelements`) silently dropped a missing subkey (acting
as if `skip_missing` were always on) and passed non-dict parent elements
through as loop items, so the two-term and three-term forms diverged too.

**Fix.** The parser keeps the keyword's lookup TERMS (`loop_subelements_terms`
plus a scalar marker), and `TaskExecutor#resolve_loop_subelements` templates
each term the way ansible does and hands the list to
`Krikri::SubelementsLookup`, the shared implementation of the real plugin.
The plugin's term-count, first-term, missing-key and element-type refusals,
and its `skip_missing` flag, now all come from one place. Undefined term
references keep the loop-source error shape (`Task failed: 'nope' is
undefined` with the Origin at the keyword's value), which also matches real.

**Case.** All the shapes above, the working two-term/three-term controls
first and every failing task carrying `ignore_errors: true` so the whole
transcript is recorded. Real prints the `[ERROR]` block only for the first
task carrying a given message, so the repeated refusals appear as the bare
fatal line; krikri already matches that. `expected.out` is real ansible-core
2.21.6, captured with
`bin/krikri-capture-case test/fixtures/divergence/2830-subelements-arity-error`.
