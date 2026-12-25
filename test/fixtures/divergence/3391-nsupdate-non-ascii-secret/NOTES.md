# #3391 - nsupdate decodes non-ASCII key_secret like Python's binascii

- Issue: https://github.com/weirdbricks/krikri/issues/3391
- Class: tier 1 behaviour plus output (TSIG key decoding failed inside krikri
  where real ansible proceeded to the DNS query)

**What diverged.** `community.general.nsupdate` hands `key_secret` to
dnspython's `dns.tsigkeyring.from_text` -> `dns.tsig.Key`, which decodes it
with `base64.decodebytes(secret.encode())`: Python's `binascii.a2b_base64`
over the UTF-8 bytes. Bytes outside the base64 alphabet - every non-ASCII
byte included - are discarded, data characters clear pending padding, and
only the final partial quad needs `=`; the two binascii error wordings are
caught by the module's `except binascii_error` and wrapped in `TSIG key
error: ...`.

krikri's old `python_base64_error` counted Crystal characters with
`char.alphanumeric?` (which counts non-ASCII letters/digits as data) and
then gave the raw string to Crystal's `Base64.decode`, so:

- `AAAAé`: real discarded the UTF-8 bytes of `é`, decoded `AAAA`, built the
  key and reached `DNS server error: (ConnectionRefusedError) ...`; krikri
  counted five data characters and failed with binascii's 1-mod-4 message.
- `é`: real decoded to an empty secret and reached the DNS error; krikri
  failed in base64 decoding.
- mid-string padding (`abc==d`): real's binascii continues decoding the data
  characters after it; Crystal's decoder rejected the `=` instead.

**Fix.** `plugins/nsupdate.cr`'s `python_base64_decode` implements
binascii's non-strict decoder over the UTF-8 bytes (discard non-alphabet
bytes including all non-ASCII ones, clear padding on data characters, check
the final partial quad's padding) and returns binascii's error wordings.

**Fixture.** No DNS server is needed: `127.0.0.1:1` is deterministically
refused on every dev host and CI, so the first two tasks and the mid-padding
task must print the connection error and only `aaaé` fails with `TSIG key
error: Incorrect padding`. `inventory.ini` pins `/usr/bin/python3`; there is
no `env.txt` because the collection lives beside the pinned ansible-core in
the capture/replay Python path.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 + community.general.
