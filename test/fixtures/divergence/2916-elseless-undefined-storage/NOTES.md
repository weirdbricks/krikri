# #2916 - an else-less conditional cannot be stored as a variable value

- Issue: https://github.com/weirdbricks/krikri/issues/2916
- Class: behaviour (tier 1: a task that runs where real fails) plus
  structured output (the storage-refusal chain)

**What diverged.** A task argument that is one whole `{{ }}` span holding a
false else-less inline conditional renders as "" inside a longer string, but
ansible refuses to put that raw base `Undefined` into variable storage:

    Error rendering template: Type 'Undefined' is unsupported for variable storage.

krikri flattened the value to text ("" or its `"undefined"` sentinel) and ran
the task. The same value reaches a module argument, `set_fact`, a variable's
own value and a whole-template `when:` clause.

**Why.** The strict whole-template span now asks the engine for the result's
own undefined value: only `CondExprUndefined` (the false else-less conditional)
is refused, while the marker an unresolved name yields keeps its own
`'name' is undefined` failure.
