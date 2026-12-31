# 3718 - comparison evaluator bare rescue swallows a structured-probe engine failure

Issue: https://github.com/weirdbricks/krikri/issues/3718

## What diverged

`ComparisonEvaluator#evaluate_simple_value_typed` retypes a numeric-looking
comparison operand by probing the Jinja engine. The probe wrapped
`evaluate_structured` in a bare `rescue nil`, so an engine failure (a filter
plugin that ran and raised, a test/lookup plugin failure, template recursion)
was swallowed and the hand-rolled fallback value was used. For
`{{ ((true) | length) == 1 }}` real ansible fails the task because `len(bool)`
is a TypeError; krikri silently compared the fallback value and printed False.

## Cause

The bare rescue at `comparison_evaluator.cr` discarded every exception from the
structured retype probe. The probe now propagates those failures and converts
a filter-plugin TypeError to the same plugin-failure wording real prints.
