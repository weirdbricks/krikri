# #3656 - truthy/falsy ignored convert_bool

- Issue: https://github.com/weirdbricks/krikri/issues/3656

**What diverged.** Ansible's `truthy`/`falsy` tests accept `convert_bool`
(keyword or positional) and run `convert_bool.boolean()` on the operand before
`bool()`, catching its `TypeError` and falling back to plain truthiness.
krikri ignored args/kwargs and always used plain Python truthiness, so
`'false' is truthy(convert_bool=True)` was True and
`'false' is falsy(convert_bool=True)` was False.

`expected.out` is real ansible-core 2.21.6.
