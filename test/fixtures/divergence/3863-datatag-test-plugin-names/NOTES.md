# 3863 - variable-sourced int/float report datatag class in test-plugin TypeErrors

- Issue: https://github.com/weirdbricks/krikri/issues/3863
- Class: test-plugin error parity (split from #3829, #3827, #3834)

## What diverged

Variables read from an ansible play/role scope reach filters and tests as
Python datatag subclasses (`_AnsibleTaggedInt` / `_AnsibleTaggedFloat`), so
the any/all, subset/superset and contains test-plugin TypeErrors name those
classes when the operand came from a variable:

- real 2.21.6: `The test plugin 'ansible.builtin.any' failed:
  '_AnsibleTaggedInt' object is not iterable`
- krikri:      `The test plugin 'ansible.builtin.any' failed:
  'int' object is not iterable`

bool and NoneType stay plain (`bool`, `NoneType`) even from variables, and
literal operands keep their plain names. The fix threads `AnyValue`'s
`ansible_tagged` provenance through the engine test registrations and the
hand-rolled `ConditionalEvaluator` subset/superset path, and its helper
type-name mapping (`py_type_name`) now accepts a tagged flag.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
