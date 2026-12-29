# 3622 - set_fact key matching varnamekey marker

- Issue: https://github.com/weirdbricks/krikri/issues/3622
- Class: parameter wire / user key colliding with VARNAME_KEY_TYPE_PREFIX

## What diverged

`set_fact` with the literal key `\uE000varnamekey:7\uE001k` was decoded as a
non-string varname-key marker and failed with "Invalid variable name 'k' of
type 'int'." instead of real's string-key refusal for the literal key text.
krikri now escapes marker characters in YAML keys and reports real's
`Invalid variable name '\ue000varnamekey:7\ue001k'.` error with the key Origin.
