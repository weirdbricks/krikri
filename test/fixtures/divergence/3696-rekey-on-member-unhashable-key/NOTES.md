# #3696 - rekey_on_member serializes unhashable list/dict member keys

- Issue: https://github.com/weirdbricks/krikri/issues/3696

**What diverged.** Real `ansible.builtin.rekey_on_member` builds a Python dict
keyed by each item's `member` value, so a list or dict member raises Python's
`TypeError: unhashable type: '_AnsibleLazyTemplateList'` (or
`_AnsibleLazyTemplateDict`), wrapped as a filter plugin failure. krikri
JSON-serialized the key through `json_native_key`'s fallback and returned a
mapping keyed by `"[1]"` instead of failing.

`expected.out` is real ansible-core 2.21.6.
