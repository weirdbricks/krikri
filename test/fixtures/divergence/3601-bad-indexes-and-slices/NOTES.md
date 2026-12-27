# #3601 - bad indexes, slices and unusual `in` operands word errors differently

- Issue: https://github.com/weirdbricks/krikri/issues/3601
- Task: indexing, slicing and membership over values that cannot support the operation
- Class: tier 1 behaviour (wrong wording, swallowed failure, or spurious success)

**What diverged.** Index and subscript misses were reworded from hand-rolled
message matching instead of the engine's structured Undefined/TemplateError
fields, so `n[1]`, `d[1]`, `range(3)[7]` and `not l[9]` named the wrong
object type or quoted integer keys. `when:` membership delegated to a
hand-rolled check that swallowed unhashable-item and non-iterable-container
TypeErrors (and evaluated the left operand strictly too early), so
`l in d` skipped and `nope in n` blamed the undefined name. `debug: var:` of
a list whose member divides by zero omitted the `Error rendering template: `
prefix. Subscript misses now word from object_type/attribute/key, and
membership uses the engine's Python semantics with runtime type names.
Dict slicing (`d[0:1]`) raised a Runtime `slice(0, 1, None)` error instead of
being modeled as an undefined value, so `| default(...)`, `is defined` and
`when:` all fail the task like ansible-core 2.21.6.

**Fixture.** Localhost debug tasks for the issue expressions and the
matching `when:` forms, including debug `var:` over a container whose leaf
template fails.
