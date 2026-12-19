# 3108 - flow-map task args report the failing entry's value token

- Issue: https://github.com/weirdbricks/krikri/issues/3108
- Source: kpg batch 3108-a probe (p13_flowmap), template/Jinja engine axes
- Class: tier-1 structured output (`Origin:` error context)

A task arg written as a flow-map entry (`- debug: {msg: "{{ x }}"}`) fails
arg finalization with a `<<< caused by >>>` chain whose innermost `Origin:`
real points at the entry's VALUE token - its first character, quote
included (column 20 for `{msg: "{{ ... }}"}`, the second entry's own value
for `{verbosity: 0, msg: ...}`, the value after `{ msg: ` for a spaced
entry). krikri located only block-style `key:` values and fell back to the
module key's column (7) for `{`-opened entries, or reported the key's own
column for later entries. `locate_param_key_position` now scans same-line
entries at `{`/`,`/whitespace boundaries and returns the value token's
position (issue #3108, live-verified vs 2.21.6).
