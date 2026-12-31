# Issue #3712

https://github.com/weirdbricks/krikri/issues/3712

`ExpressionReadPaths#whole_value_children` carried a duplicate
`call_children(node)` branch that `collect` had already consumed for every
call/filter/test node, so calls never reached it. The dead branch suggested a
call could fall through to whole-value handling, where its method attribute
would be read as a dict key instead of its static `.get(key)` path.

This case pins real ansible-core 2.21.6's lazy-container behavior for a method
call inside a whole-value sequence: `[d.get('a')]` renders only member `a`,
leaving the sibling's failing lookup unrun.
