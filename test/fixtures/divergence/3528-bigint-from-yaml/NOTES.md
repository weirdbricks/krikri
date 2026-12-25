# 3528 - bigint sentinel treated as str by from_yaml/from_yaml_all/from_json

- Issue: https://github.com/weirdbricks/krikri/issues/3528
- Class: output text / shape - missing deprecation, wrong shape/error

## What real does (ansible-core 2.21.6)

A wide YAML int (`big: 999999999999999999999999`) is a Python int
(`_AnsibleTaggedInt`) to real ansible, not a string:

- `from_yaml` and `from_yaml_all` deprecate the non-string input with type
  `'int'` and Origin at the variable's YAML node, and return the scalar
  unchanged. `from_yaml_all` does NOT wrap it in a one-element list.
- `from_json` fails with Python's `json.loads` TypeError wording:
  `the JSON object must be str, bytes or bytearray, not _AnsibleTaggedInt`,
  wrapped as `The filter plugin 'ansible.builtin.from_json' failed: ...`.

Both the inline task-argument path and the `.j2` template path are pinned.
`vars` declares `big` (inline tasks) and `big_template` (templates) so real's
once-per-Origin deprecation dedup does not suppress the template path's own
warning block.

## What krikri did

Krikri carries a wide YAML int as a `BIGINT_SENTINEL_PREFIX` string, and the
string-input gates tested `raw.is_a?(String)` / `as_s?` without excluding it:
no deprecation fired, `from_yaml_all` parsed the sentinel as YAML text and
returned a one-element list, and `from_json` succeeded by parsing the digits
as a JSON string.

## Fixture

`expected.out` is `bin/krikri-capture-case`'s capture from real ansible-core
2.21.6.
