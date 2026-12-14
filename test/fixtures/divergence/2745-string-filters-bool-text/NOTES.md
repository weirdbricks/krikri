# #2745 - string filters stringify booleans as JSON

- Issue: https://github.com/weirdbricks/krikri/issues/2745
- Class: core filter plugins (string shaping via Python `str()`)

**What diverged.** The shared string-filter handler map (b64encode, md5,
sha1, checksum, quote, to_uuid and friends) converted its operand with
`JSON::Any#to_s`, which words a bool as `true`/`false` and None as the empty
string. ansible-core feeds the operand through `to_text`/`to_bytes` (Python
`str()`), so the same value becomes `True`/`False`/`None`. The difference is
visible in the output itself (`true | b64encode` hashed `true` and encoded to
`dHJ1ZQ==`, real encodes `True` to `VHJ1ZQ==`) and far more so in digests,
where a bool hashed the wrong text.

**Fixture.** One `debug:` listing the issue's repros: bool through b64encode,
md5, quote, sha1, checksum and to_uuid, plus None through b64encode and a
float through quote to pin that the already-correct spellings stay put.
`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
