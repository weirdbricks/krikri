# #3652 - dict2items key_name/value_name unhashable containers stringified

- Issue: https://github.com/weirdbricks/krikri/issues/3652

**What diverged.** Real `ansible.builtin.dict2items` builds each result dict
with `key_name` and `value_name` as its keys, so a list or dict passed as
either argument raises Python's `TypeError: unhashable type:
'_AnsibleLazyTemplateList'` (or `_AnsibleLazyTemplateDict`), wrapped as a
filter plugin failure. krikri stringified the argument with `py_str` and
returned a string key instead of failing.

`expected.out` is real ansible-core 2.21.6.
