# 3819 - map with attribute= ignores positional filter args

- Issue: https://github.com/weirdbricks/krikri/issues/3819
- Class: filter behavior (split from the #3661 audit sweep, no role)

## What diverged

Jinja's `prepare_map` enters the attribute branch only when no positional
filter argument was supplied (`if not args and "attribute" in kwargs`).
With a positional filter argument, the named filter runs per item and the
kwargs - the stray `attribute` included - go to it untouched, so CPython
refuses the call:

    The filter plugin 'ansible.builtin.upper' failed: do_upper() got an
    unexpected keyword argument 'attribute'

krikri's engine-side `map` registration took the attribute branch
first whenever `attribute=` was present, ignoring the positional `upper`
and silently returning the extracted values (`["x"]`, task ok).

## Fixture

The issue's minimal playbook verbatim. `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6 (env.txt drops
this box's CryptographyDeprecationWarning capture noise); the tool's
`exit_code.txt` pins real's rc=2 for the failed task, which the replay
asserts alongside the transcript.