# 3880 - truthy/falsy ignore extra positionals and argument-binding errors

- Issue: https://github.com/weirdbricks/krikri/issues/3880
- Source: audit sweep of src/krikri/krikri_jinja_filters.cr (kind: engine); no role
- Class: test-plugin call-binding failure wording

`truthy`/`falsy` are Python functions `(value, convert_bool=False)`, so
CPython rejects a call before the body runs when it gives extra positional
arguments, binds an argument both positionally and by keyword, or passes an
unknown keyword. krikri read `args[0]? || kwargs["convert_bool"]?` and silently
ignored everything else, so `'x' is truthy(true, false)` returned true instead
of failing with:

    The test plugin 'ansible.builtin.truthy' failed: truthy() takes from 1 to 2 positional arguments but 3 were given

The case also pins the duplicate `convert_bool`/`value` and unknown-keyword
wording for both `truthy` and `falsy` (live-verified vs ansible-core 2.21.6).

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 (env.txt drops this box's CryptographyDeprecationWarning
capture noise).
