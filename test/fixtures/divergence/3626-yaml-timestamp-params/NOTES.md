# #3626 - YAML timestamp/date scalar parameters

- Issue: https://github.com/weirdbricks/krikri/issues/3626
- Playbook: hand-written (no generator or real-role source; the case pins
  every shape an unquoted YAML date/datetime scalar takes through debug
  parameters and vars)
- Class: YAML 1.1 date/datetime scalar typing - Python str(date)/str(datetime)
  text in templated renders vs. ISO-8601 'T' text when a raw parameter value
  is JSON-serialized by a module result

Real ansible-core 2.21.6 resolves unquoted YAML date/timestamp scalars through
PyYAML to Python `datetime.date` / `datetime.datetime` objects. When such a
scalar is a module parameter passed raw (a literal `debug: msg: ...`, or a
date/timestamp leaf inside a container), the debug result JSON-encodes it with
Ansible's JSON encoder as ISO-8601: a naive datetime prints
`"2026-03-10T01:02:03"`, an explicit `+00:00` aware one prints
`"2026-03-10T01:02:03+00:00"` and a date prints `"2026-03-10"`. In contrast,
when the object is rendered through Jinja as text, `str()` produces
`"2026-03-10 01:02:03"` (space separator, timezone only when aware), and
`type_debug` reports `date` / `datetime` / `datetime`. `to_json` uses the ISO
'T' form.

krikri's YAML parser resolved these scalars to Crystal `Time` values and its
conversions flattened them into ISO-Z / Python-str forms inconsistently across
the literal-parameter, container-leaf, whole-span template and mixed-text
render paths. This case pins all of them.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
