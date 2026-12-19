# 3111 - `from_json` must parse Python's non-finite JSON constants

- Issue: https://github.com/weirdbricks/krikri/issues/3111
- Modules: `set_fact`/`debug` (serialization axis), `from_json` filter
- Class: tier-1/2 (task failure + structured output)

## What diverged

`{{ '{"a": Infinity}' | from_json }}` failed the task here ("The filter
plugin 'ansible.builtin.from_json' failed: Expecting value: line 1
column 1 (char 0)") where real ansible-core 2.21.6 parses the payload -
Python's `json.loads` accepts the bare `NaN`/`Infinity`/`-Infinity`
constants that `json.dumps` writes for a non-finite float - and hands
the play a dict of float('inf')/float('nan') typed `float` (issue
#3111's Infinity/NaN serialization axis, the parse half of 119c82843's
rendering work).

## Why

Three strict spots, one root cause:

1. `Krikri::BigJson.parse` (bigint_json.cr) - the module-wire and
   filter parse - only rewrote wide integers before a strict
   `JSON.parse`; the bare constants now rewrite into the same E000
   sentinel strings the native wire uses and the parse restores each to
   the real Float64.
2. The krikri-jinja engine's own `from_json` (krikri_jinja_filters.cr)
   called plain `JSON.parse`, so the STRUCTURED evaluation bailed and
   the template fell to the text fallback mid-value.
3. `VariableLookup#format_value`'s container case (the internal
   render-to-text-JSON-parse-back round trip) called Crystal's
   `to_json`, which raises "Infinity not allowed in JSON"; it now
   renders through `encode_native_wire_json` (byte-identical for every
   value without a non-finite float).

## Fixture

Minimal repro (no role); `expected.out` was captured from real
ansible-core 2.21.6 with `bin/krikri-capture-case`.
