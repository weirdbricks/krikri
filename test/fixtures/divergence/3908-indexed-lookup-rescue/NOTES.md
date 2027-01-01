# #3908 - engine_indexed_lookup swallows lookup failures

- Issue: https://github.com/weirdbricks/krikri/issues/3908
- Task: `debug` whose `msg` has a lookup in a bracket index of a chained hash expression
- Class: tier 1 behaviour (a failed lookup succeeded as `undefined` instead of failing the task)

**What diverged.** The hand-rolled walk stopped at `.copy()` on the hash
base's list value, so `resolve_indexed` fell through to
`VariableLookup#engine_indexed_lookup`. Its bare `rescue` swallowed
`LookupPluginError` (and the other lookup failure types), turning a failed
lookup into undefined; real ansible fails the task with the lookup plugin's
message. The early `lookup(`/`query(` guard also skipped engine evaluation
for the same shape, missing the `q(...)` alias.
