# 3789 - subelements reports missing key instead of TypeError for unhashable field item

- Issue: https://github.com/weirdbricks/krikri/issues/3789
- Class: ansible.builtin.subelements filter field-item typing

## What diverged

The subelements filter stringified every non-string field item before looking
it up in the iterated dict, so a list field `['a']` became the string key
`"['a']"` and raised a missing-key error. Real ansible subscripts the dict
with the list itself, raising Python's `TypeError: unhashable type:
'_AnsibleLazyTemplateList'`, which the filter reports as `the key ['a'] should
point to a dictionary, got '{'a': [1]}'`.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
