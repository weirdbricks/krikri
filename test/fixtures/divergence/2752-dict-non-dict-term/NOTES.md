# #2752 - the `dict` lookup accepted a non-dict term

- Issue: https://github.com/weirdbricks/krikri/issues/2752
- Class: behaviour (the task succeeded where real fails it)

**What diverged.** `lookup('dict', 'x')` must fail the task with
`The lookup plugin 'dict' failed: the 'dict' lookup plugin expects a
dictionary, got 'x' of type <class 'str'>)`. krikri returned an empty
result and succeeded, so a typo'd or wrong-typed term silently produced
no rows.

**Why.** Both implementations treated anything that was not a mapping as
an empty one: the engine arm read `terms[0].raw.as?(Hash) || {}`, and
the hand-rolled `lookup_dict` returned its `"undefined"` sentinel when
the parsed term was not a hash. `dict.py` raises `AnsibleError` for every
non-`Mapping` term, printing `str(term)` and `type(term)`. The fix makes
both arms raise the plugin's own message, iterates every term (real
`extend`s the rows per term rather than reading only the first), and
decodes stored non-string dict keys back to their real values.

**Fixture.** The issue's `'x'` term as a task argument and inside a
template, plus the valid-dict shapes the arm must keep answering (a
`query()` row list and its Python-repr template rendering).
`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
