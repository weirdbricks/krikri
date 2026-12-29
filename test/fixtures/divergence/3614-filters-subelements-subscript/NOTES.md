# #3614 - subelements non-dict element message omitted the subscript suffix

- Issue: https://github.com/weirdbricks/krikri/issues/3614

**What diverged.** The `subelements` filter's `values[subelement]` subscript
raises a Python `TypeError` for a non-dict/list element. Real wraps that as
`the key <key> should point to a dictionary, got '<value>': <subscript error>`
(list element: `list indices must be integers or slices, not str`; scalar
element: `'<type>' object is not subscriptable`). krikri's filter stopped
after `got '<value>'`, dropping the Python exception text.

**Fix.** The filter registration appends the matching Python subscript error
text (list/str index-type wording, or `'<python type>' object is not
subscriptable`) to the `should point to a dictionary` failure.

**Case.** Both debug-msg shapes from the issue plus the `when:` form over a
list element, each `ignore_errors: true`. `expected.out` is real ansible-core
2.21.6, captured with
`bin/krikri-capture-case test/fixtures/divergence/3614-filters-subelements-subscript`.
