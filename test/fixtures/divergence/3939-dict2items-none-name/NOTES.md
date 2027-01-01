# #3939 - dict2items serializes key_name/value_name None as 'null' instead of 'None'

Issue: https://github.com/weirdbricks/krikri/issues/3939

**What diverged.** Real `ansible.builtin.dict2items` uses the `key_name` /
`value_name` argument as a Python dict key, so an explicit `None` becomes the
Python string `"None"` in the serialized result. krikri rendered it as JSON's
`"null"` via `mapping_field_name`, unlike other scalar keys such as `True`
(`"true"`).

`expected.out` is real ansible-core 2.21.6.
