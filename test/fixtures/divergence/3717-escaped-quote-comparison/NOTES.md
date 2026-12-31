# 3717 - comparison_evaluator split_outside_quotes ignores backslash escapes

Issue: https://github.com/weirdbricks/krikri/issues/3717

`ComparisonEvaluator#split_outside_quotes` toggled quote state on every quote
byte and ignored backslash escapes. In `'a\'b' < 3` the escaped quote ended the
quoted region early, so the closing quote pushed the scanner back "inside" the
literal and the `<` operator was skipped, making `evaluate` fall through to
`false`. Real ansible-core 2.21.6 finds the operator and fails the ordering
comparison with "'<' not supported between instances of 'str' and 'int'".
The scanner now uses the shared `QuoteScanState`.
