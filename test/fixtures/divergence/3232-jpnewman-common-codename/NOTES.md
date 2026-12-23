# #3232 - include_vars failed load drops the changed_when:/failed_when: verdicts

- Issue: https://github.com/weirdbricks/krikri/issues/3232
- Role: jpnewman.common (Load OS Codename variables task)
- Class: output gap, `include_vars` failure path

## What diverged

`jpnewman.common`'s "Load OS Codename variables, if exists" task includes a
missing vars file with `changed_when: False` and `ignore_errors: True`. Real
ansible evaluates `changed_when:` over the include_vars action's failed
result, so the fatal dump and the register carry `changed_when_result: false`
(live-verified against ansible-core 2.21.6). krikri evaluated the clause only
to decide `failed_when:` suppression and threw the evaluated result away, so
the verdict keys were missing from the displayed and registered failure result.

## Root cause

`finish_include_vars_failure` ran `apply_changed_failed_when` over a throwaway
minimal dict and discarded it unless `failed_when: false` suppressed the
failure; `display_include_vars_item_failure` (looped/with_first_found shapes)
did not evaluate the clauses at all. Args-finalization failures (an undefined
path) are raised before ansible's clause evaluation, so they must keep
skipping it.

## Fix

The action-level failure result is built once and run through the normal
changed_when:/failed_when: evaluation; its verdict fields, replacement msg,
and suppressed-success shape are kept on both solo and looped results.

## Case

The issue's failing task verbatim (with `ansible_lsb.codename` pinned) and
`expected.out` captured by `bin/krikri-capture-case` from ansible-core 2.21.6.
