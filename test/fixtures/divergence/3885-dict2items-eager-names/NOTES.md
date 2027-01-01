# #3885 - dict2items resolves key_name/value_name eagerly

- Issue: https://github.com/weirdbricks/krikri/issues/3885

**What diverged.** Real `ansible.builtin.dict2items` builds each result dict
inside the loop over the input mapping, so an unhashable `key_name` is never
evaluated when the mapping is empty: `{{ {} | dict2items(key_name=[1]) }}`
returns `[]`. krikri resolved `key_name`/`value_name` before iterating and
raised `unhashable type: '_AnsibleLazyTemplateList'` for the empty dict too.

`expected.out` is real ansible-core 2.21.6.
