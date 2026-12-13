# 2750 - subelements silently skipped a missing subkey

- Issue: https://github.com/weirdbricks/krikri/issues/2750

## What diverged

`ansible.builtin.subelements` raises `could not find '<key>' key in iterated
item '<item>'` when a parent lacks the subkey, unless the third term is a dict
with `skip_missing: true`. krikri contributed zero rows silently, so a typo'd
or absent subkey kept the task going instead of failing it.

## What this case pins

The failure and its exact message, the third-term dict spelling that skips
incomplete parents (`skip_missing: false` still failing), the fact that a
`skip_missing=` keyword is ignored by the plugin, the dotted subkey path
(including a missing nested key), a dict first term iterating its values, a
`skipped` loop item contributing nothing, and `server[ports]` staying a literal
key rather than bracket path syntax. The last three tasks pin the hand-rolled
evaluator's arm through a `command:` argument.

`expected.out` is real ansible-core 2.21.6's transcript, captured with
`bin/krikri-capture-case` (never from krikri).
