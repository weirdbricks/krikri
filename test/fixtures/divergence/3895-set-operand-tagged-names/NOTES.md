# 3895 - set-filter TypeErrors name datatag classes for variable operands

- Issue: https://github.com/weirdbricks/krikri/issues/3895
- Class: set-filter error parity (follow-up to #3863)

## What diverged

Variables read from an ansible play/role scope reach filters as Python
datatag subclasses, so the set filters' non-iterable TypeErrors name
`_AnsibleTaggedInt` / `_AnsibleTaggedFloat` when the operand came from a
variable:

- real 2.21.6: `The filter plugin 'ansible.builtin.difference' failed:
  '_AnsibleTaggedInt' object is not iterable`
- krikri:      `The filter plugin 'ansible.builtin.difference' failed:
  'int' object is not iterable`

Bool, NoneType and literal operands keep their plain names. The fix threads
`AnyValue`'s `ansible_tagged` provenance through the engine set-filter
registrations into `FilterCore.set_operand_items`, whose type-name helper
already accepts a tagged flag for #3863's test filters.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
