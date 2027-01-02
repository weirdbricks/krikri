# #3899: to_uuid namespace parse error wording for a 32-char non-hex string

Issue: https://github.com/weirdbricks/krikri/issues/3899

Python's `uuid.UUID()` raises "badly formed hexadecimal UUID string" only when
the normalized hex is not 32 characters long; a 32-char non-hex namespace then
fails in `int(hex, 16)` with "invalid literal for int() with base 16: '<hex>'".
krikri's rescue collapsed both ValueError paths to the wrong-length wording.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
