# #3796 - lookup('template') turns an unknown-test render failure into "undefined"

- Issue: https://github.com/weirdbricks/krikri/issues/3796
- Class: tier 1 (task must fail, not succeed with a sentinel) + tier 2
  (unknown-name error wording + Origin chain)

## What diverged (live-verified against ansible-core 2.21.6)

`lookup('template', 't.j2')` rendered a file whose `{{ 1 is bogus }}` names
an unregistered test. Real ansible compiles the looked-up file, the
TemplateAssertionError unwinds out of the lookup plugin, and the task fails
with the four-stanza finalization chain: the params stanza shortens to
`Error while resolving value for 'msg'.` and a fourth stanza carries
`Syntax error in template: No test named 'bogus'.` with
`Origin: <WORK>/t.j2:1` + the caret excerpt. krikri's `lookup_template`
caught the engine's unknown-test failure in its generic rescue and returned
the literal string `"undefined"`, so the task SUCCEEDED with
`msg: "undefined"`.

The DIRECT `{{ 1 is bogus }}` task param already failed correctly (the
param-substitution UnknownTestError rescue wraps the wording); only the
lookup path swallowed it.

## Fix

`lookup_template`'s rescue chain re-raises `VariableSubstitutor::UnknownTestError`
before the generic rescue-to-"undefined", attaching the looked-up file
(`template_origin`) - the renderer attaches the engine error's line
(`template_origin_line`). `resolving_value_error` carries both onto the
param-level wrapper, and `finalization_cause_shapes` renders the fourth
stanza's Origin with `ErrorBlock.line_origin_context` (line + caret) - the
path-only Origin of the #1512 undefined-variable miss is kept for that
shape. The sibling compile-time test-name CLASSIFICATION (#3797) is untouched.

## Case

The issue's minimal repro verbatim (playbook + `t.j2` beside it);
`expected.out` is `bin/krikri-capture-case`'s capture from ansible-core
2.21.6.