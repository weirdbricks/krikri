# #3608 - urlencode on a list loses the filter-plugin error and names no filter

- Issue: https://github.com/weirdbricks/krikri/issues/3608
- Task: `['a','b'] | urlencode` in a task argument and in a `.j2` template
- Class: tier 1 behaviour (wrong error wording / missing filter wrapper)

**What diverged.** `{{ ['a','b'] | urlencode }}` failed with "Syntax error in
template: No filter named 'urlencode'." on the hand-rolled path, and on the
engine path with a bare unpack error. Real ansible-core 2.21.6 wraps both in
`The filter plugin 'ansible.builtin.urlencode' failed: not enough values to
unpack (expected 2, got 1)`. The engine's pair-unpack errors now carry
CPython's expected/got wording, krikri exposes urlencode on the hand-rolled
filter path, and both paths wrap failures as the filter plugin failure.
