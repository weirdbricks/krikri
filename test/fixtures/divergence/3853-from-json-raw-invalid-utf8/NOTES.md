# 3853 - `from_json` parses raw invalid-UTF-8 bytes where real ansible refuses

- Issue: https://github.com/weirdbricks/krikri/issues/3853
- Modules: `debug` (templating), `from_json` filter, `file` lookup
- Class: tier 1 (engine) - task failure wording

## What diverged

`lookup('file', 'bad.json') | from_json` under `when:` - where `bad.json`
is the three raw bytes `22 FF 22` (`"` + an invalid-UTF-8 byte + `"`) -
skipped the task here, where real ansible-core 2.21.6 fails it with its
profile decoder's UTF-8 refusal: "Refusing to deserialize an invalid
UTF8 string value: 'utf-8' codec can't encode character '\udcff' in
position 0: surrogates not allowed", with the MODULE_STRICT_UTF8_RESPONSE
help as the chain's third record. The file lookup's DataLoader-style
decode emits the surrogateescape deprecation first in both engines.

## Why

Split from the #3801 investigation, which fixed the lone-surrogate
*escape* side (`\ud800` as six ASCII chars): Crystal's JSON parser
refuses those escapes itself, and `PyJson.from_json_error` reproduces
ansible's decoder stage on the parse FAILURE path. Raw invalid-UTF-8
bytes are the opposite side: the file lookup's DataLoader decode
(`Lookups::TextDecoding.decode_loader_text`) parks each undecodable byte
as the engine's surrogateescape twin (U+F780+(b-0x80), `SurrogateEscape`),
and any JSON parser scans `"<twin>"` through - the parse SUCCEEDS, so the
refusal never ran. CPython's own surrogateescape decode stands the byte
as the lone surrogate U+DCFF, which ansible's profile decoder refuses
inside `raw_decode` - live-verified vs 2.21.6, including the
`ED A0 80` (UTF-8-encoded surrogate) shape, which stands as a run of
three surrogates.

`JsonSurrogateRefusal.refusal_detail`'s string-literal scan now also
reports surrogateescape twins and raw invalid bytes (each standing for
CPython's U+DC80+(b-0x80), positions counted in decoded characters), and
`FilterCore.from_json` / the krikri-jinja `from_json` filter run it on
the parse SUCCESS path via `PyJson.from_json_refusal`. The twin range is
the engine-wide surrogateescape representation, so a from_json input
carrying a genuine U+F780..U+F7FF character is refused too - the engine
treats that range as surrogateescape bytes everywhere else as well.

## Capture note

`env.txt` pins `PYTHONWARNINGS=ignore` for this capture host's
cryptography DSA deprecation warning (same note as case
3801-from-json-lone-surrogate).