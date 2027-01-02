# #3943: parse_test accepts positional arguments after keyword arguments

Issue: https://github.com/weirdbricks/krikri/issues/3943

The Jinja parser's `parse_test` duplicated the call-argument loop without the
`elsif !kwargs.empty?` guard that `parse_call_args_until_close` has, so
`1 is eq(a=1, 2)` parsed and invoked the test instead of failing at compile
time with Python/Jinja's "positional argument follows keyword argument" syntax
error. Real ansible-core 2.21.6 emits `Syntax error in template: invalid syntax
for function call expression` before any test lookup runs.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
