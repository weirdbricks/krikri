# #3970 - dict2items key_name=none serializes the result key as "None" instead of "null"

Issue: https://github.com/weirdbricks/krikri/issues/3970

## What diverged

`dict2items(key_name=none)` builds a dict with a real Python `None` key. Real
ansible's callback display dump stringifies that key as `str(None)` -> `"None"`
(covered by #3939), but its JSON/YAML filters use Python's `json.dumps` /
PyYAML, which spell a `None` key `"null"`. krikri stored the name as the
literal string `"None"`, so `to_json`, `to_nice_json`, `to_yaml` and
`to_nice_yaml` all leaked `"None"`.

`expected.out` is real ansible-core 2.21.6 (`bin/krikri-capture-case`).
