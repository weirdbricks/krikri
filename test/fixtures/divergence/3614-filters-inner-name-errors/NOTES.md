# #3614 - inner filter/test names in map/select/reject/selectattr/rejectattr

- Issue: https://github.com/weirdbricks/krikri/issues/3614

**What diverged.** `map`/`select`/`reject`/`selectattr`/`rejectattr` resolve
their inner filter/test name at runtime. In a hand-rolled `when:` expression
the engine bypassed krikri-jinja's outer filter-plugin wrapper: an unknown
inner filter in `map` leaked `No filter named 'nosuchf'.` (which the
conditional path classified as a compile-time `Syntax error in expression`),
while an unknown inner test in `select`/`reject`/`selectattr`/`rejectattr`
fell through to the defined-presence default and silently kept the unfiltered
list instead of failing.

Real ansible-core 2.21.6 reports the OUTER filter plugin's failure:

```
The filter plugin 'ansible.builtin.map' failed: No filter named 'nosuchf'.
The filter plugin 'ansible.builtin.select' failed: No test named 'nosucht'.
```

and likewise names reject/selectattr/rejectattr as the wrapping plugin.

**Fix.** `FilterEngine`'s `map` branch catches `UnknownFilterError`/
`UnknownTestError` from the inner `apply` and wraps them as a
`FilterPluginError` naming `ansible.builtin.map`; `filter_select.cr` validates
explicit test names in select/reject/selectattr/rejectattr against the
engine's known test library and raises the outer filter's `FilterPluginError`
for an unknown one. `ConditionalEvaluator` keeps already-wrapped
`The filter plugin '...'` messages bare instead of turning them into
`Syntax error in expression` wording.

**Case.** All five failing `when:` clauses, each `ignore_errors: true` so the
transcript records their exact wrapper messages. `expected.out` is real
ansible-core 2.21.6, captured with
`bin/krikri-capture-case test/fixtures/divergence/3614-filters-inner-name-errors`.
