# #3763 - lazy container copy() owner and type diverge

- Issue: https://github.com/weirdbricks/krikri/issues/3763

**What diverged.** `copy` is a Python method defined on the tagged base
classes `_AnsibleTaggedList`/`_AnsibleTaggedDict`, so real prints a bound
method named after that base with type `method`. krikri treated it as a
built-in method on the lazy wrapper, printing an address and type
`builtin_function_or_method`.

`expected.out` is real ansible-core 2.21.6.
