# #3604 - lazy container reads, hostvars and failing inner lookups

- Issue: https://github.com/weirdbricks/krikri/issues/3604
- Task: hostvars(selected sibling), list subscript, dict sibling, template
  lookup lazy render, serializer on an untaken branch, failing lookup in a
  template lookup
- Class: tier 1 behaviour (unselected lookup fails or runs instead of the
  selected value rendering)

**What diverged.** Hostvars prepared every host/entry key (failing on an
unselected sibling's lookup), list subscripts rendered every element, and
`lookup('template')` prepared containers whole so an unselected sibling
lookup ran/failed. The whole-structure serializer check used source regexes
and forced rendering inside an untaken conditional branch, and a template
lookup with a failing inner lookup returned `"undefined"` instead of failing.
Read paths now narrow hostvars/list/template preparation to the selected
AST accesses, forcing is decided from the parsed AST, and lookup/plugin
failures propagate as task failures.
