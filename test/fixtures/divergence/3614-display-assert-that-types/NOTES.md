# #3614 - assert that: nested lists and JSON-looking strings keep their types

- Issue: https://github.com/weirdbricks/krikri/issues/3614

module_params' marked_list_member only marked scalar non-strings, so a
nested YAML list was comma-joined ("1,2") and failed as a syntax error;
meanwhile decode_that_items heuristically JSON-parsed any string starting
with `[`/`{`, so a plain string expression `"[1, 2]"` became a native
list. Every non-string YAML member is now marked and decoded, and plain
strings are always evaluated as expressions.
