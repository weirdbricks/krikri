# #3642 - lazy list index/remove/sort render as built-in methods

- Issue: https://github.com/weirdbricks/krikri/issues/3642

**What diverged.** Real's `_AnsibleLazyTemplateList` defines `pop` in Python
and inherits `index`, `remove` and `sort` from `_AnsibleLazyTemplateMixin`
(ansible-core 2.21.6 `_lazy_containers.py`), so `attr()` on them yields bound
method objects with type `method` and the repr
`<bound method _AnsibleLazyTemplateList.<name> of ['a']>`. krikri's
`LazyMethods::LIST_METHODS` only recognized `pop`, so the other three fell
through to the built-in method path: `<built-in method index of
_AnsibleLazyTemplateList object at 0x0>` and type
`builtin_function_or_method`. The same root also breaks storing one
(`set_fact`), which real rejects with `Type 'method' is unsupported for
variable storage.`

`expected.out` is real ansible-core 2.21.6.