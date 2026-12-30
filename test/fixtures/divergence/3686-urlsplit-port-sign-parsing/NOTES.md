# #3686 - urlsplit accepted signed ports and misreported out-of-range errors

- Issue: https://github.com/weirdbricks/krikri/issues/3686
- Confirmed against ansible-core 2.21.6 (localhost, local connection)

## What diverged

`parse_urlsplit_port` used Crystal's `String#to_i64?`, which accepts a leading
sign or whitespace, before checking the 0-65535 range. CPython checks
`port.isascii() and port.isdigit()` first and raises `Port could not be cast
to integer value as '...'` for signs, whitespace and non-ASCII digits; only
ASCII digit strings (parsed at arbitrary precision) reach the range check, so
huge digit runs raise `Port out of range 0-65535`.

## Case

The issue's signed-port tasks plus spaced, leading-zero/empty
and huge-port shapes, with failures ignored.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/3686-urlsplit-port-sign-parsing`,
never from krikri's own output.
