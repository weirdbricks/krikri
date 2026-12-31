# 3844 - `to_json` must restore user-marker tokens in NUL dict keys

- Issue: https://github.com/weirdbricks/krikri/issues/3844
- Modules: `debug` (templating), `to_json` filter
- Class: tier 1 (engine) - serialized output leaks an internal escape token

## What diverged

A play `vars:` dict whose key contains a NUL byte (`"\0i:123": present`)
rendered `{{ d | to_json }}` as the internal ingress escape token
`\uE000\uE000N` (printed `\ue000\ue000N` under the default ensure_ascii)
where real ansible-core 2.21.6 writes the key back as the json.dumps
`\u0000` escape. `to_nice_json` leaked the same token.

## Why

`escape_user_markers` tokenizes NUL (and U+E000-U+E002) at ingress, and
the JSON dumps serialized the token verbatim: ensure_ascii then escaped
the token's raw U+E000 characters to `\ue000` text, past the reach of the
display boundary's `unescape_user_markers` (which only matches raw
characters). The fix restores the tokens at emission - after the
KEY_MARKER/bigint sentinel checks run on the still-escaped originals,
because a restored NUL key can be byte-identical to a marked non-string
key (`KEY_MARKER` is NUL itself). `to_nice_json` gets the same treatment
through `PyDump.json`'s opt-in `unescape_user` (the plugin-wire callers
of that serializer keep it off).

## Capture note

`env.txt` pins `PYTHONWARNINGS=ignore` for this capture host's
cryptography DSA deprecation warning.