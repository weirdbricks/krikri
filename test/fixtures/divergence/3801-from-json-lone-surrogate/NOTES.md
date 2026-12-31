# 3801 - `from_json` misreports a lone-surrogate JSON escape

- Issue: https://github.com/weirdbricks/krikri/issues/3801
- Modules: `debug` (templating), `from_json` filter
- Class: tier 1 (engine) - task failure wording

## What diverged

`'"\\ud800"' | from_json` under `when:` failed the task here with
"The filter plugin 'ansible.builtin.from_json' failed: Expecting value:
line 1 column 1 (char 0)" where real ansible-core 2.21.6 reports its
profile decoder's UTF-8 refusal: "Refusing to deserialize an invalid
UTF8 string value: 'utf-8' codec can't encode character '\ud800' in
position 0: surrogates not allowed", with the MODULE_STRICT_UTF8_RESPONSE
help as the chain's third record.

## Why

Crystal's JSON parser refuses a lone-surrogate `\ud800` escape with its
own "Unterminated UTF-16 sequence", which `FilterCore.from_json`'s rescue
rewrote through `PyJson.error_message`'s scan-clean "Expecting value"
fallback. CPython's scanner ACCEPTS the escape; it is ansible's decoder
stage - which checks the decoded strings for UTF-8 encodability inside
`raw_decode`, before `decode()` notices trailing data - that refuses it.
`PyJson.from_json_error` now reproduces that stage order (scanner syntax
errors first, then the refusal bounded to the first value, then trailing
data), and `PluginFailure.split_chain` folds the refusal's help text onto
its Origin-less cause record like the other chained plugin causes.

## Capture note

`env.txt` pins `PYTHONWARNINGS=ignore` for this capture host's
cryptography DSA deprecation warning (same note as case
3800-from-json-nesting-depth).