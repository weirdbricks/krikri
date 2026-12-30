# 3690 - to_uuid namespace parser rejects brace-wrapped and dashed UUID forms

Issue: https://github.com/weirdbricks/krikri/issues/3690

## What diverged

`to_uuid`'s namespace argument was parsed by Crystal's `UUID.new`, which
accepts only rigid hyphenated, bare-hex or lowercase-URN spellings. Python's
`uuid.UUID()` strips surrounding braces, drops `urn:`/`uuid:` prefixes and
ignores every hyphen before requiring 32 hex digits, so real ansible accepts
`{361E6D51-FAEC-444A-9079-341386DA8E2E}` and arbitrarily placed dashes;
krikri raised "badly formed hexadecimal UUID string".

## Cause

`Krikri::VariableSubstitutor::FilterCore.to_uuid` normalized nothing before
delegating to `UUID.new`. `parse_uuid` now mirrors Python's normalization.
