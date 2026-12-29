# #3626 - date/datetime set_fact values and date/datetime mapping keys

- Issue: https://github.com/weirdbricks/krikri/issues/3626
- Playbook: hand-written (no generator or real-role source; pins the
  set_fact value shapes for native date/datetime literals plus the
  validate_variable_name refusal for date/datetime fact and stats keys)
- Class: YAML 1.1 date/datetime scalar typing in set_fact values, and
  caused-by Origin/help text for date/datetime mapping keys

Real ansible-core 2.21.6 stores unquoted YAML date/datetime literals in
set_fact as native Python `datetime.date` / `datetime.datetime` objects:
`type_debug` prints `date` / `datetime` / `datetime`, mixed-text rendering
uses Python `str(datetime)` (`"pre 2026-03-10 01:02:03 post"`), a whole-span
template `{{ f_dt }}` and `debug: var: f_dt` JSON-encode the value with the
ISO-8601 'T' form (`"2026-03-10T01:02:03"`), and `to_json` uses the ISO form
for all three.

A date/datetime key in set_fact or set_stats `data` is rejected by
`validate_variable_name` with `Invalid variable name of type 'date'` /
`Invalid variable name of type 'datetime'` (Python str() of a date/datetime
prints no quotes in the name interpolation). Like int/float the YAML loader
tags a date/datetime key with an Origin, so the two-segment `caused by`
block points at the key's own position and carries the variable-name help
text. Both set_fact and set_stats tasks have `ignore_errors: true` so the
playbook exits 0.

krikri's YAML parser resolved these scalars to Crystal `Time` values, stored
them as ISO-Z strings in facts, and dropped the key's YAML type (and Origin)
when keys were stringified to `Hash(String, String)`. This case pins both the
value shapes and the key refusal output.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
