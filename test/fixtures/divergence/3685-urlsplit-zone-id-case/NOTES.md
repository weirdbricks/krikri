# #3685 - urlsplit lowercased the IPv6 zone identifier

- Issue: https://github.com/weirdbricks/krikri/issues/3685
- Confirmed against ansible-core 2.21.6 (localhost, local connection)

## What diverged

`urlsplit('hostname')` lowercased the whole bracketed host, including the
`%zone` suffix; real ansible (CPython's `SplitResult.hostname`) lowercases only
the address before `%`, so `%tESt` stays `%tESt`.

## Case

The issue's `debug` task asserting the JSON-quoted hostname for
`http://[fe80::1%tESt]/`.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case test/fixtures/divergence/3685-urlsplit-zone-id-case`,
never from krikri's own output.
