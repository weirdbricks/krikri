# Issue #3866

- Issue: https://github.com/weirdbricks/krikri/issues/3866
- Diverged: `numeric_key_dicts | map(attribute='0')` over a variable-sourced
  dict with the string key `'0'` succeeded here, where real ansible-core
  2.21.6 fails it with
  "ansible._internal._templating._lazy_containers._AnsibleLazyTemplateDict
  object has no element 0".
- Why: Jinja's `_prepare_attribute_parts` turns an ALL-DIGIT attribute segment
  into an integer BEFORE `Environment.getitem`, so a mapping's string key
  `'0'` is never consulted. Krikri's `item_or_attr` - the resolver behind the
  `attribute=` of `sort`, `map`, `selectattr`, `rejectattr`, `sum` and
  `groupby` - consulted the mapping's string key first (`raw[name]?`), so a
  variable-sourced dict carrying a plain string key `'0'` hit it and
  `map`/`sort(attribute='0')` silently returned/sorted that value. A dict
  LITERAL missed only accidentally: the type-preserving key encoding stores
  its numeric-looking string key as `s:0`, so #3824's repro already failed
  correctly, while a variable-sourced dict's key stays a plain string and hit.
- Fix: `item_or_attr` now treats an all-digit segment as an integer - a mapping
  is matched on its INTEGER key only (via `dict_lookup`), a list/string is
  indexed - and skips the string-key lookup and the `get_attr` fallback for it
  (`get_attr`'s own mapping fallback would consult the string key again). A
  mapping with a true integer key is still indexed, and the list/string
  indexing (#3823) and the literal-miss wording (#3824) are unchanged.

The same resolver backs `sort`, so `sort(attribute='0')` over such a dict now
misses too (real fails it); the wording of a `sort` attribute miss is a
separate, pre-existing gap and is not part of this case.

Expected transcript captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.