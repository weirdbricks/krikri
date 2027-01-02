# 3940 - items2dict skips CPython argument-binding validation

- Issue: https://github.com/weirdbricks/krikri/issues/3940
- Source: audit sweep of src/krikri/krikri_jinja_filters.cr (kind: engine); no role
- Class: tier-1 behaviour (filter argument validation)

Ansible's items2dict calls `list_of_dict_key_value_elements_to_dict(mylist,
key_name='key', value_name='value')`, so CPython validates the call before
the function body runs. Real ansible-core 2.21.6 reports an unknown keyword
argument (`bogus`), too many positional arguments (`takes from 1 to 3
positional arguments but 4 were given`), and a positional/keyword collision
(`got multiple values for argument 'key_name'`). krikri ignored excess
positionals and unknown keywords and bound colliding positional/keyword
arguments instead. The filter now performs the same keyword-in-call-order
binding checks before the positional overflow check.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
