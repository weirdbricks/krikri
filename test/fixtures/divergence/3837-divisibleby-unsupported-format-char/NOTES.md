# 3837 - divisibleby returns false for unsupported format character instead of raising

- Issue: https://github.com/weirdbricks/krikri/issues/3837
- Source: audit sweep of src/krikri/krikri_jinja_filters.cr (kind: engine); no role
- Class: tier-1 behaviour (test verdicts)

`divisibleby` on a string operand applies Python's `%`-formatting, and
CPython rejects a conversion character it does not implement - `'%q' %
2` raises `ValueError: unsupported format character 'q' (0x71) at
index 1` - so real ansible fails the task with that divisibleby
test-plugin failure. #3835/#3836's scan stopped at "a conversion exists
and completes" and returned false for every conversion character,
including ones CPython does not implement. The scan now checks the
conversion character against CPython's implemented set (the switch in
Objects/unicodeobject.c's unicode_format_arg_format) and raises
CPython's exact wording: the character prints verbatim between 31 and
126 and as `?` outside that range, the codepoint follows as bare
lowercase hex, and the index counts codepoints from the format string's
start.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.