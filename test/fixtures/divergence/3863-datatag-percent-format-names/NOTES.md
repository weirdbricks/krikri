# 3863 - variable-sourced values report datatag class in %-format TypeErrors

- Issue: https://github.com/weirdbricks/krikri/issues/3863
- Class: percent-format error parity (split from #3829, #3827, #3834)

## What diverged

Python's `%` string formatting names the operand's runtime type on a failed
conversion. A variable-sourced string/list arrives as `_AnsibleTaggedStr` /
`_AnsibleLazyTemplateList`, while a literal keeps plain `str`/`list`:

- real 2.21.6: `%d format: a real number is required, not _AnsibleTaggedStr`
- krikri:      `%d format: a real number is required, not str`

The fix makes the engine's `type_label` honor `AnyValue#ansible_tagged?` and
re-handles the engine's `%` binary operator with the original boxed operands
so the tag is not dropped before `py_format` reports the type.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
