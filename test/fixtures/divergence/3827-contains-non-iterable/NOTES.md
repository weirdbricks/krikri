# #3827 - contains on a non-iterable raises real's TypeError

- Issue: https://github.com/weirdbricks/krikri/issues/3827

Real's `contains` test is Python's `item in value`: a non-iterable container
(int, float, bool, NoneType) raises `argument of type '<type>' is not
iterable`, which the test-plugin wrapper surfaces as a task failure. krikri's
engine test registration fell through to `else false`, so
`{{ 5 is contains(1) }}` rendered `false` and the task succeeded. The fix
raises the Python TypeError wording through the same plugin-failure wrapper
the any/all tests use.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`; krikri output is never used as the recording.