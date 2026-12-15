# #2865 - urldecode decodes + as a space

- Issue: https://github.com/weirdbricks/krikri/issues/2865

Real's `urldecode` is `urllib.parse.unquote_plus`, which turns `+` into a
space; krikri used Crystal's `URI.decode`, which leaves it alone. The fix
uses `URI.decode(..., plus_to_space: true)` so `'a%20b+c'` renders `a b c`
while `%2B` still renders a literal plus.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`; krikri output is never used as the recording.
