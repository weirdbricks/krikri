# `json_file`

`json_file` - a JSON file editor with no Ansible counterpart (ansible-core and
community.general ship only the in-memory `json_query`/`json_patch` filters), so
a playbook using it does not run under `ansible-playbook`. Both `json_file:` and
`krikri.json_file:` spellings resolve.

It sets or removes one key of a JSON document in place (dotted `key:`, any JSON
`value:` with optional `value_type:` (`json`/`string`), a `changes:` list for
several keys, `state:`, `create:`, `backup:`, `indent:`, owner/group/mode and
SELinux arguments, check mode and `--diff`), modeled on `ini_file`'s shape.
