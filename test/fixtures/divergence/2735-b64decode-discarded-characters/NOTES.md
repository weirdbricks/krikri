# #2735 - `b64decode` rejects characters Python discards

- Issue: https://github.com/weirdbricks/krikri/issues/2735

**What diverged.** `b64decode` is `base64.b64decode(validate=False)`, so
characters outside the base64 alphabet (`!`, spaces, newlines, the url-safe
`-`/`_`) are discarded. krikri rejected any such input. Python only fails when
the remaining data is malformed, with `binascii`'s own wording: `Incorrect
padding`, or `Invalid base64-encoded string: number of data characters (N)
cannot be 1 more than a multiple of 4` when the count is one over a multiple
of four.

**Fixture.** `'!!!'`, `'YWJj\n'`, `'YWJj===='`, `'YWJj='`, `'-_'` and the
`b64decode`+`b64encode` round trip pin the success shapes; `'a b c'` and
`'YWJ'` pin `Incorrect padding` from a task argument and a `.j2` template.
Non-string `123` and `[1, 2]` fail through ansible's own `to_bytes`
conversion, also with `Incorrect padding`.
