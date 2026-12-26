# #3566 - errors= on a lookup whose run() raises

- Issue: https://github.com/weirdbricks/krikri/issues/3566
- Task: `debug` whose value calls a role-local python lookup or a builtin one
- Class: tier 1 behaviour (a tolerated failure failed the task; wrong value)

**What diverged.** ansible applies `errors=` to any exception out of a plugin's
`run()`. krikri decided it separately per plugin: a python lookup only honoured
`ignore` (and gave an empty value, not None/`[]`), several builtin ones none of
it, and the value was case-folded where ansible compares it exactly.

`errors=` guards `run()` only. A failure from a term, a keyword, a templated
value or a file (any nested lookup) is not the outer lookup's to swallow.
