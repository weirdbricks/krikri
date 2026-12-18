# #3003 (audit follow-up) - bare-dict `with_first_found: {files:, paths:}` is skipped

- Issue: https://github.com/weirdbricks/krikri/issues/3003 (the audit that found this)
- Class: parse gap, `with_first_found:` parser

## What diverged (live-verified against ansible-core 2.21.6)

`with_first_found:`'s dict form is written two ways: the canonical
one-element list (`- files: [...]` with optional `paths:`/`skip:`) and the
wrapper-less bare mapping (`with_first_found: {files: [...], paths: [...]}`).
Real's with_<lookup>: machinery feeds the bare mapping to the first_found
lookup as ONE dict term - byte-identical behavior to the canonical form.
krikri's `parse_first_found`/`first_found_skip?`/`parse_first_found_paths`
only walked LIST terms, so the bare mapping fell into the scalar arm and
died on a Hash cast (`Cast from Hash(YAML::Any, YAML::Any) to String
failed`), and the parser reported "Skipping task in play ..." - the whole
task silently vanished from the run.

## Root cause

The three `with_first_found:` parse helpers had no bare-mapping arm, and
`loop_first_found_string_form` (the strict-render flag for the scalar
`with_first_found: "{{ var }}"` form) keyed off "not a list", so a bare
mapping would have inherited the string form's strict rendering too.

## Fix

The dict-term handling is factored into `first_found_term_candidates`/
`first_found_term_paths` and reused for the wrapper-less mapping (one dict
term, same files:/paths:/skip: rules), and `first_found_string_form?` is
now true only for a genuine scalar.

## Case

A role loading platform vars through both spellings of the dict form
(`paths:` resolves through the role's own vars/ search stack), with
`expected.out` captured from ansible-core 2.21.6 via
`bin/krikri-capture-case`.

Note: a play-level `paths:` entry anchors only against role/include
context dirs in this engine (a pre-existing gap this case deliberately
avoids - the canonical list form misses identically there, so it is not
this parse-shape bug).
