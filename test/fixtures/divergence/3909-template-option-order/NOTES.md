# 3909 - template option checks run in ansible's own order

- Issue: https://github.com/weirdbricks/krikri/issues/3909
- Module: `ansible.builtin.template`

## What diverged

`template.py` coerces its string-typed options with `ensure_type` first, then
checks `state is not None`, then `src`/`dest` presence, then
`newline_sequence`. krikri's pre-action gate checked `src`/`dest` first and
never ran the string-option coercion there, so `state: present` alone
reported "src and dest are required" and a list-valued `src: [1]` reported
"src and dest are required" instead of "Invalid value provided for 'string': [1]".

## Fixture

The two failing tasks from the issue, run against localhost.
