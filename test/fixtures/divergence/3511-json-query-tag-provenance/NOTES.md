# 3511 - community.general.json_query: ansible-tagged value provenance

- Issue: https://github.com/weirdbricks/krikri/issues/3511
- Class: output gap (jmespath.py type checks over ansible-tagged values)

## What diverged

krikri could not tell at the json_query call whether its input came from
ansible vars (tagged) or from from_json / a literal / a filter (plain), so
it never failed numeric functions/subtypes on tagged vars data, mis-worded
mixed-list class names as plain builtins, and always worded scalar root
errors "unknown" even for plain values.

## What real does

community.general's json_query patches jmespath's accepted type map for
_AnsibleTaggedStr/_AnsibleLazyTemplateList/_AnsibleLazyTemplateDict, but
jmespath.py still compares type(value).__name__ exactly against its static
type map. YAML/CLI vars, inventory vars and set_fact scalar results arrive
tagged: numeric functions (abs/ceil/floor), numeric subtypes (sum/avg/min/
max/sort) and sort_by/min_by/max_by keys reject them with "unknown" or the
_Ansible* class name. String signatures/subtypes accept tagged strings.
to_string() returns a string argument unchanged, so a tagged string stays
tagged for a by-function key; keys() of a vars dict yields tagged key strings,
while from_json and literal dict keys stay plain str.
from_json, literal expression values, and set_fact containers built through
from_json stay plain and keep plain wording (number/string/int).

## Coverage

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
