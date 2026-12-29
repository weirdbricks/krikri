# #3616 - constructed strict/use_vars_plugins boolean spellings

- Issue: https://github.com/weirdbricks/krikri/issues/3616
- Area: constructed inventory plugin options

**What diverged.** `constructed_bool?` only accepted YAML booleans and the
strings true/yes/on/1, so YAML `use_vars_plugins: 1` and `strict: t` were
false. Real parses these options through `boolean(strict=False)`: YAML
bools, integer 0/1, float 0.0/1.0, and the full string word list
(y/yes/on/1/true/t and n/no/off/0/false/f), with unknown values false.
`01-constructed.yml` uses numeric `use_vars_plugins: 1` so it reads
`group_vars/web.yml`; `02-strict.yml` uses string `strict: t` so an undefined
compose expression fails that source with real's parse warning block.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
