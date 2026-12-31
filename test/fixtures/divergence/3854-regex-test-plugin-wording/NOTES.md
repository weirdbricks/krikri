# 3854 - engine regex tests fail with the raw PCRE wording, not the test-plugin failure

- Issue: https://github.com/weirdbricks/krikri/issues/3854
- Class: test-plugin failure wording/typing (synthetic local repro, no role;
  found during a #3719 fix attempt, different root cause)

## What diverged

A pattern the engine-registered regex tests (`is search` / `is match` /
`is regex`) cannot compile leaked `FilterCore.cached_regex`'s bare
`raise String` Exception (a generic `Exception`, not a `TestPluginError`),
so no rescue that re-raises typed plugin errors could catch it and the task
failed with the raw re.error text under the wrong wrapper:

- bare span `{{ 'abc' is search('[') }}`:
  `Task failed: Action failed: unterminated character set at position 0`
- hostvars-subscript variant (the #3719 triage repro shape):
  `Error while resolving value for 'msg': Error rendering template:
  unterminated character set at position 0`

ansible-core 2.21.6 fails the task with its test-plugin failure instead:

    The test plugin 'ansible.builtin.search' failed: unterminated character set at position 0

The wording's positions are Python's, relative to the pattern the user
wrote - krikri compiles `\A(?:<pattern>)` for `match`/`fullmatch`, whose
own offsets run 3 characters late, so the translation must scan the raw
pattern (the split the ConditionalEvaluator's when:-side regex path already
makes).

## Fixture

The issue's two example shapes: the bare span and the hostvars-subscript
variant from the #3719 triage repro (`hostvars['abc' is search('[')].who`).
Both tasks carry `ignore_errors` so one transcript pins both.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 (env.txt drops this box's CryptographyDeprecationWarning
capture noise).