# 3664 - to_nice_json drops json.dumps kwargs and string indent

- Issue: https://github.com/weirdbricks/krikri/issues/3664
- Class: jinja filter option forwarding

## What diverged

Real `ansible.builtin.to_nice_json` is
`to_nice_json(a, indent=4, sort_keys=True, **kwargs)`: it pops `separators`
and forwards the remaining keywords to `json.dumps`, so `ensure_ascii=false`
is honored, a string `indent` is repeated per nesting level, and an unknown
keyword fails inside `JSONEncoder.__init__`:

- `{'a':'é'} | to_nice_json(ensure_ascii=false)` -> `"{\n    \"a\": \"é\"\n}"`
- `{'a':1} | to_nice_json(indent='2')` -> `"{\n2\"a\": 1\n}"`
- `{'a':1} | to_nice_json(bogus=1)` -> `The filter plugin 'ansible.builtin.to_nice_json' failed: JSONEncoder.__init__() got an unexpected keyword argument 'bogus'`

krikri read only `indent` and `sort_keys`, coerced indent through `any_int`
(so `'2'` fell back to 4), ignored `ensure_ascii` and other kwargs, and
silently dropped unknown keywords.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
