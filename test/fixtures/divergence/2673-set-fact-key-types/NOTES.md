# #2673 - set_fact/set_stats: a non-string key names its YAML type in the refusal

- Issue: https://github.com/weirdbricks/krikri/issues/2673
- Playbook: hand-written (there is no generator or real-role source: the
  krikri-playbook-generator only ever writes string fact keys, so no round
  can reach this - the case was first noted as uncovered in
  `2648-set-fact-value-shapes/NOTES.md`)
- Class: validate_variable_name refusal text + cause Origin, for
  set_fact fact names and set_stats `data` keys

Real ansible-core 2.21.6 (`utils/vars.py validate_variable_name`) names a
non-string name's type: `set_fact: {1: 2}` fails with
`Invalid variable name '1' of type 'int'.`, a bool key renders through
Python str() (`'True' of type 'bool'`), a null key `'None' of type
'NoneType'`, a float `'1.5' of type 'float'` - while a QUOTED `'1'` stays
typeless. The cause segment differs by type, because real's YAML loader
tags int/float/date/datetime keys with an Origin but passes bool/None
singletons through untagged: int/float causes point at the key's own
position, a bool cause prints `Origin: <unknown>` plus the key's text,
and a None cause prints no Origin block at all (the help text joins the
message line).

krikri kept none of that: `Task#params` is `Hash(String, String)`, the
parser stringified every key (`key.to_s` - "true" for a bool, "" for
null), so the refusal lost the type (and for bool/null the very display
text). The fix carries the key's native YAML type on the wire for the
two action plugins that validate arg keys as variable names (set_fact
fact names, set_stats `data` sub-keys - the latter inside the `data`
value's JSON payload, whose keys can only be strings), re-derives it
after key templating (`"{{ 1 }}"` / `"{{ true }}"` / `"{{ none }}"` keys
name int/bool/NoneType too), and names it in the refusal the way
`validate_variable_name` builds it. `register:`'s own validation (the
same function, task-load) got the same typed refusal for a non-string
literal, including the projection-dict key form.

Deliberately NOT modelled: a MIXED-type key set (`{1: 1, a: 2}`) crashes
in real's task-args finalization (`sorted(set(...))` over mixed types)
with an operand order that varies between runs - no validate call ever
runs there. Same-type multi-key order IS real's numeric `sorted()`
(pinned by the two-int-keys task: `2` is named, not YAML-first `10`).

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
