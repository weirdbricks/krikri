# #0007 - Python objects in variable storage: methods, range, namespace, joiner

- Task: templating a Python object into task args / variable storage
- Class: tier 1 behaviour (refusal wording, object repr and refusal chain)

**What diverged.** ansible-core refuses Python objects it cannot store in
variable storage: bound methods (`d.items`, `l.append`, `s.upper`), `range()`,
`namespace()` and `joiner()` all fail with `Type '<type>' is unsupported for
variable storage.` and print the object's repr as the innermost record, while
an unstorable object nested inside a list or dict is refused at the same depth.
krikri's old attribute/subscript probes reported a missing attribute for the
method reads and silently answered a list or `undefined` for ranges and
namespaces.

**Fixture.** One debug task per refusal plus the `| string` form of a bound
method (which renders its repr as a plain string).
