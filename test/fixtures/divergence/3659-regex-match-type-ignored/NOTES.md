# 3659 - regex test ignores match_type and its validation

- Issue: https://github.com/weirdbricks/krikri/issues/3659
- Class: test plugin argument handling

## What diverged

ansible-core's `regex` test (`plugins/test/core.py`) validates `match_type`
against `search`, `match`, and `fullmatch`, then dispatches to
`re.search`, `re.match`, or `re.fullmatch` via `getattr`. krikri registered
`regex` with `search` semantics only: it ignored the argument, so
`regex('b', match_type='fullmatch')` returned true for `'abc'`, and an invalid
`match_type` did not raise the test plugin failure.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
